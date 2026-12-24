import 'dart:math' as math;

import 'models.dart';
import 'plan.dart';

/// How the saves are laid out on the Saves tab.
enum SaveSort { newest, nearest, name, rating }

/// [places] (newest first, as they come) in the order asked for. "Nearest" writes each distance on its place;
/// without knowing where you are, or for places that lack what is being sorted by, the usual order stays.
List<Place> sortSaves(
  List<Place> places,
  SaveSort by, {
  (double, double)? from,
  Map<int, double> scores = const {},
}) {
  switch (by) {
    case SaveSort.newest:
      return places;
    case SaveSort.nearest:
      if (from == null) return places;
      return _by(
        [for (final p in places) p.copyWith(distanceM: metresFrom(from, p))],
        (p) => p.distanceM,
        (a, b) => a.compareTo(b),
      );
    case SaveSort.name:
      return _by(places, (p) => _bare(p.name), (a, b) => a.compareTo(b));
    case SaveSort.rating:
      return _by(places, (p) => scores[p.id], (a, b) => b.compareTo(a));
  }
}

/// A steady sort: equals keep their order, and the ones without a [key] go last.
List<Place> _by<K>(
  List<Place> places,
  K? Function(Place) key,
  int Function(K, K) order,
) {
  final keyed = [for (final (i, p) in places.indexed) (key(p), i, p)];
  keyed.sort((a, b) {
    final x = a.$1, y = b.$1;
    if (x == null || y == null) {
      return x == null && y == null
          ? a.$2 - b.$2
          : x == null
          ? 1
          : -1;
    }
    final o = order(x, y);
    return o != 0 ? o : a.$2 - b.$2;
  });
  return [for (final k in keyed) k.$3];
}

/// "The Bombay Canteen" files under B, and "Café" next to "Cafe".
String _bare(String name) {
  var s = name.trim().toLowerCase();
  s = s.replaceFirst(RegExp(r'^the\s+'), '');
  const from = 'àáâãäåçèéêëìíîïñòóôõöùúûüýÿ';
  const to = 'aaaaaaceeeeiiiinooooouuuuyy';
  return s.splitMapJoin(
    RegExp('[$from]'),
    onMatch: (m) => to[from.indexOf(m[0]!)],
  );
}

int? metresFrom((double, double) from, Place p) {
  final here = Place(id: 0, name: '', type: '', lat: from.$1, lng: from.$2);
  return metresApart(here, p)?.round();
}

/// The places to draw from when asked "where shall we go?", in the order they come out: somewhere you haven't been,
/// and what is within reach (25 km) before what would be a journey.
List<Place> drawOrder(
  List<Place> places,
  math.Random dice, {
  (double, double)? from,
}) {
  final all = [
    for (final p in places)
      if (!p.visited)
        from == null ? p : p.copyWith(distanceM: metresFrom(from, p)),
  ]..shuffle(dice);
  bool near(Place p) => (p.distanceM ?? 1 << 30) <= 25000;
  return [...all.where(near), ...all.where((p) => !near(p))];
}
