// Trips: places shared out over days, in an order that doesn't double back, with honest distances and dates.
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:spotlist/models.dart';
import 'package:spotlist/plan.dart';

Place _p(int id, double? lat, double? lng, {String type = 'cafe'}) =>
    Place(id: id, name: 'P$id', type: type, lat: lat, lng: lng);

Collection _trip(int id, int days, DateTime? start) => Collection(
  id: id,
  title: 'T$id',
  plan: TripPlan(days: days, start: start),
);

List<int> _ids(Iterable<Place> ps) => [for (final p in ps) p.id];

void main() {
  group('the order of a day', () {
    test('goes along the road, not back and forth', () {
      final road = [
        for (final i in [3, 0, 4, 1, 2]) _p(i, 12.97, 77.6 + i / 100),
      ];
      final got = _ids(bestOrder(road));
      expect(got, anyOf(equals([0, 1, 2, 3, 4]), equals([4, 3, 2, 1, 0])));
    });

    test(
      'is never longer than the order they came in, and keeps every place',
      () {
        final r = math.Random(7);
        for (var n = 1; n <= 60; n += 7) {
          final ps = [
            for (var i = 0; i < n; i++)
              _p(i, 19 + r.nextDouble() / 5, 72.8 + r.nextDouble() / 5),
          ];
          final best = bestOrder(ps);
          expect(_ids(best).toSet(), hasLength(n));
          expect(dayMetres(best), lessThanOrEqualTo(dayMetres(ps) + 1));
        }
      },
    );

    test('starts where they are staying', () {
      final day = [
        _p(1, 12.90, 77.6),
        _p(2, 12.95, 77.6, type: 'accommodation'),
        _p(3, 12.99, 77.6),
      ];
      expect(bestOrder(day).first.id, 2);
      expect(bestOrder(day.take(2).toList()).first.id, 2);
    });

    test('a place with no spot on the map goes last', () {
      expect(_ids(bestOrder([_p(1, null, null), _p(2, 1, 1)])), [2, 1]);
      expect(bestOrder([]), isEmpty);
    });
  });

  group('sharing places out over days', () {
    test('neighbours land on the same day', () {
      // two towns 40 km apart
      final ps = [
        for (var i = 0; i < 4; i++) _p(i, 15.5 + i / 1000, 73.8),
        for (var i = 4; i < 8; i++) _p(i, 15.1 + i / 1000, 73.9),
      ];
      ps.shuffle(math.Random(3));
      final days = spreadOverDays(ps, 2);
      expect(
        [for (final d in days) d.map((p) => p.id < 4).toSet().length],
        [1, 1],
      );
      expect([for (final d in days) d.length], [4, 4]);
    });

    test('a faraway pair gets a day of its own even when that is uneven', () {
      final ps = [
        for (var i = 0; i < 10; i++) _p(i, 19.07 + i / 500, 72.87),
        _p(10, 15.5, 73.8), _p(11, 15.501, 73.8), // Goa, not Mumbai
      ];
      final days = spreadOverDays(ps, 2);
      expect(
        {
          for (final d in days)
            _ids(d).toSet().containsAll({10, 11}) && d.length == 2,
        },
        {true, false},
      );
    });

    test('evenly spaced places make days of the same size', () {
      final ps = [for (var i = 0; i < 12; i++) _p(i, 12.9 + i / 200, 77.6)];
      expect([for (final d in spreadOverDays(ps, 4)) d.length], [3, 3, 3, 3]);
    });

    test('no place is lost, whatever the numbers', () {
      final r = math.Random(5);
      for (final n in [0, 1, 2, 5, 30, 90]) {
        for (final days in [1, 2, 7, 30]) {
          final ps = [
            for (var i = 0; i < n; i++)
              _p(i, 10 + r.nextDouble(), 76 + r.nextDouble()),
          ];
          final got = spreadOverDays(ps, days);
          expect(got, hasLength(days));
          final ids = _ids(got.expand((d) => d));
          expect(ids, hasLength(n), reason: '$n places, $days days');
          expect(ids.toSet(), hasLength(n));
        }
      }
    });

    test('a big list is planned in no time', () {
      final r = math.Random(5);
      final ps = [
        for (var i = 0; i < 400; i++)
          _p(i, 10 + r.nextDouble(), 76 + r.nextDouble()),
      ];
      final w = Stopwatch()..start();
      spreadOverDays(ps, 14);
      expect(w.elapsedMilliseconds, lessThan(4000));
    });
  });

  group('one more place', () {
    final day = [_p(1, 12.90, 77.6), _p(2, 12.92, 77.6), _p(3, 12.96, 77.6)];
    test('goes where it is least out of the way', () {
      expect(slotFor(day, _p(9, 12.94, 77.6)).$1, 2);
      expect(slotFor(day, _p(9, 12.89, 77.6)).$1, 0);
      expect(slotFor(day, _p(9, 12.97, 77.6)).$1, 3);
      expect(slotFor([], _p(9, 12.97, 77.6)), (0, 0));
      expect(slotFor(day, _p(9, null, null)).$1, 3);
    });

    test('never goes before the hotel', () {
      final stay = [_p(1, 12.90, 77.6, type: 'accommodation'), day[1]];
      expect(slotFor(stay, _p(9, 12.89, 77.6)).$1, isNot(0));
    });

    test('lands on the day that is nearby, or a free one', () {
      final days = [
        day,
        [_p(4, 13.4, 77.6)],
        <Place>[],
      ];
      final got = fitIn(days, [
        _p(9, 13.41, 77.6),
        _p(10, 15.0, 74.0), // nowhere near anything
        _p(11, null, null),
      ]);
      expect(
        [for (final d in got) _ids(d)],
        [
          [1, 2, 3],
          [4, 9],
          [10],
        ],
      );
      expect(days[1], hasLength(1)); // the old plan is untouched, for Undo
    });
  });

  test('distances say how sure they are', () {
    expect(legLabel(20), 'Next door');
    expect(legLabel(400), 'About 7 min on foot'); // 520 m of street
    expect(legLabel(1500), 'About 25 min on foot');
    expect(legLabel(5000), 'About 6.5 km');
    expect(legLabel(40000), 'About 52 km');
  });

  group('dates', () {
    final goa = TripPlan(days: 4, start: DateTime(2027, 1, 30));
    test('the countdown', () {
      expect(countdown(goa, DateTime(2026, 12, 1)), 'In 2 months');
      expect(countdown(goa, DateTime(2027, 1, 18, 23, 59)), 'In 12 days');
      expect(countdown(goa, DateTime(2027, 1, 29, 23, 59)), 'Tomorrow');
      expect(countdown(goa, DateTime(2027, 1, 30, 0, 1)), 'Day 1 of 4');
      expect(countdown(goa, DateTime(2027, 2, 2, 22)), 'Day 4 of 4');
      expect(countdown(goa, DateTime(2027, 2, 3)), isNull);
      expect(countdown(const TripPlan(days: 2), DateTime(2027)), isNull);
      expect(
        countdown(
          TripPlan(days: 1, start: DateTime(2027, 1, 30)),
          DateTime(2027, 1, 30, 9),
        ),
        'Today',
      );
    });

    test('a clock change in between is still one day a day', () {
      expect(daysBetween(DateTime(2027, 3, 27), DateTime(2027, 3, 29)), 2);
      expect(shortDay(dayOf(DateTime(2027, 3, 27), 3)), 'Mon 29 Mar');
    });

    test('are written short', () {
      expect(tripDates(goa), '30 Jan to 2 Feb');
      expect(
        tripDates(TripPlan(days: 3, start: DateTime(2027, 1, 12))),
        '12 to 14 Jan',
      );
      expect(
        tripDates(TripPlan(days: 1, start: DateTime(2027, 1, 12))),
        '12 Jan',
      );
    });

    test('the trip to show is the one under way, else the next', () {
      final now = DateTime(2027, 1, 31, 10);
      final lists = [
        _trip(1, 3, DateTime(2027, 2, 10)),
        _trip(2, 4, DateTime(2027, 1, 30)),
        _trip(3, 2, DateTime(2027, 1, 1)), // over
        _trip(4, 2, null),
        Collection(id: 5, title: 'just a list'),
      ];
      expect(nextTrip(lists, now)?.id, 2);
      expect(nextTrip(lists, DateTime(2027, 2, 4))?.id, 1);
      expect(nextTrip(lists, DateTime(2027, 2, 14)), isNull);
      expect(nextTrip(lists, DateTime(2026, 11, 1)), isNull); // too far off
    });
  });

  group('handing a day to a maps app', () {
    final stops = [for (var i = 0; i < 4; i++) _p(i, 12.9 + i / 200, 77.5)];
    test('Google gets every stop in order', () {
      final u = Uri.parse(googleRoute(stops));
      expect(u.host + u.path, 'www.google.com/maps/dir/');
      expect(u.queryParameters, {
        'api': '1',
        'origin': '12.900000,77.500000',
        'waypoints': '12.905000,77.500000|12.910000,77.500000',
        'destination': '12.915000,77.500000',
        'travelmode': 'walking',
      });
      expect(
        googleRoute(stops),
        contains('%7C'),
      ); // the | between stops, as Google asks
      final far = googleRoute([stops.first, _p(9, 13.4, 77.5)]);
      expect(far, contains('travelmode=driving'));
      expect(far, isNot(contains('waypoints')));
    });

    test('Apple gets them too, one waypoint each', () {
      final u = Uri.parse(appleRoute(stops));
      expect(u.host + u.path, 'maps.apple.com/directions');
      expect(u.queryParametersAll['waypoint'], [
        '12.905000,77.500000',
        '12.910000,77.500000',
      ]);
      expect(u.queryParameters['source'], '12.900000,77.500000');
      expect(u.queryParameters['mode'], 'walking');
    });

    test('only an iPhone that knows these links is offered them', () {
      expect(appleTakesRoutes('Version 18.4 (Build 22E240)'), isTrue);
      expect(appleTakesRoutes('Version 26.0.1 (Build 23A355)'), isTrue);
      expect(appleTakesRoutes('Version 18.3.2 (Build 22D82)'), isFalse);
      expect(appleTakesRoutes('Version 17.6 (Build 21G80)'), isFalse);
      expect(appleTakesRoutes('something else'), isFalse);
    });

    test('a very long day goes in pieces that join up', () {
      final many = [for (var i = 0; i < 25; i++) _p(i, 12 + i / 100, 77)];
      final parts = routeParts(many);
      expect([for (final p in parts) p.length], [11, 11, 5]);
      expect(parts[0].last.id, parts[1].first.id);
      expect(parts.last.last.id, 24);
      expect(routeParts(many.take(11).toList()), hasLength(1));
      expect(routeParts(many.take(21).toList()).map((p) => p.length), [11, 11]);
      expect(googleRoute(parts.first).length, lessThan(2048));
    });
  });

  test('a plan reads back from the server in its own order', () {
    final c = Collection.fromJson({
      'id': 1,
      'title': 'Goa',
      'plan': {'days': 2, 'start': '2027-01-12', 'rev': 5},
      'items': [
        {'id': 7, 'name': 'A', 'day': 1, 'pos': 1},
        {'id': 8, 'name': 'B'},
        {'id': 9, 'name': 'C', 'day': 1, 'pos': 0},
      ],
    });
    expect(c.plan!.stops, [
      [9, 7],
      [],
    ]);
    expect(c.plan!.start, DateTime(2027, 1, 12));
    expect((c.plan!.rev, c.plan!.planned), (5, 2));
    expect(
      Collection.fromJson({'id': 1, 'title': 'x', 'plan': null}).plan,
      isNull,
    );
  });
}
