// Planning a list by day: what is on screen is what the server keeps, also when two people change it at once.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spotlist/api.dart';
import 'package:spotlist/haptics.dart';
import 'package:spotlist/models.dart';
import 'package:spotlist/offline.dart';
import 'package:spotlist/screens/plan.dart';
import 'package:spotlist/state.dart';
import 'package:spotlist/theme.dart';
import 'package:spotlist/toaster.dart';

/// A server that keeps one list of six places in two towns, and its plan.
class _Server {
  final names = ['Ada', 'Bo', 'Cy', 'Di', 'Ed', 'Flo'];
  Map<String, dynamic>? plan;
  final day = <int, int>{}, pos = <int, int>{};
  int rev = 0, puts = 0;
  bool online = true;
  Completer<void>? hold; // the next save waits for this

  Map<String, dynamic> list() => {
    'id': 5,
    'title': 'Coast',
    'emoji': '🌊',
    'role': 'owner',
    'count': 6,
    'members': [
      {'id': 1, 'display_name': 'Me', 'role': 'owner'},
      {'id': 2, 'display_name': 'You', 'role': 'editor'},
    ],
    'plan': plan == null ? null : {...plan!, 'rev': rev},
    'items': [
      for (final (i, n) in names.indexed)
        {
          'id': i + 1,
          'name': n,
          'type': 'cafe',
          'city': 'Town',
          'lat': (i.isEven ? 15.0 : 15.4) + i / 1000,
          'lng': 73.8,
          if (day[i + 1] != null) ...{'day': day[i + 1], 'pos': pos[i + 1]},
        },
    ],
  };

  void keep(Map body) {
    rev++;
    plan = {'days': body['days'], 'start': body['start']};
    day.clear();
    pos.clear();
    for (final (i, s) in (body['stops'] as List).indexed) {
      day[s['place_id']] = s['day'];
      pos[s['place_id']] = i;
    }
  }

  List<String> on(int d) =>
      ([
            for (final id in day.keys)
              if (day[id] == d) id,
          ]..sort((a, b) => pos[a]!.compareTo(pos[b]!)))
          .map((i) => names[i - 1])
          .toList();

  Future<http.Response> answer(http.Request r) async {
    if (!online) throw const SocketException('no network');
    http.Response ok(Object o) =>
        http.Response.bytes(utf8.encode(jsonEncode(o)), 200);
    if (r.url.path == '/api/collections/5/plan') {
      if (r.method == 'DELETE') {
        plan = null;
        day.clear();
        return ok(list());
      }
      puts++;
      final body = jsonDecode(r.body) as Map;
      await hold?.future;
      if (body['rev'] != null && body['rev'] != rev) {
        return http.Response(
          '{"detail":"Someone just changed this plan."}',
          409,
        );
      }
      keep(body);
      return ok(list());
    }
    if (r.url.path == '/api/collections/5') return ok(list());
    return http.Response(
      r.url.path == '/api/me' ? '{"id":1,"display_name":"Me"}' : '[]',
      200,
    );
  }
}

void main() {
  late _Server server;
  setUp(() {
    Haptics.enabled = false;
    server = _Server();
  });

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 200));
    }
  }

  Future<void> open(WidgetTester t, {bool planned = true}) async {
    t.view.physicalSize = const Size(393, 1400) * 3;
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    if (planned) {
      server.keep({
        'days': 2,
        'start': null,
        'stops': [
          for (final (id, d) in [(1, 1), (3, 1), (5, 1), (2, 2), (4, 2)])
            {'place_id': id, 'day': d},
        ],
      });
    }
    SharedPreferences.setMockInitialValues({});
    final s = AppState();
    await s.startWith(
      Api(
        'http://test',
        token: 't',
        offline: OfflineCopy.inMemory(),
        client: MockClient(server.answer),
      ),
      await SharedPreferences.getInstance(),
    );
    await t.pumpWidget(
      ChangeNotifierProvider.value(
        value: s,
        child: MaterialApp(
          theme: buildTheme(Brightness.light),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: ToastHost(key: Toasts.host, child: child!),
          ),
          home: planned
              ? const PlanScreen(id: 5)
              : Builder(
                  builder: (c) => TextButton(
                    onPressed: () =>
                        openPlan(c, Collection.fromJson(server.list())),
                    child: const Text('go'),
                  ),
                ),
        ),
      ),
    );
    await settle(t);
  }

  Future<void> close(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 20));
  }

  /// The stops on screen, top to bottom.
  List<String> shown(WidgetTester t) {
    final stops = [
      for (final n in server.names)
        if (find.byTooltip('Move $n').evaluate().isNotEmpty)
          (t.getTopLeft(find.byTooltip('Move $n')).dy, n),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    return [for (final s in stops) s.$2];
  }

  testWidgets('a new plan puts each town on a day of its own', (t) async {
    await open(t, planned: false);
    await t.tap(find.text('go'));
    await settle(t);
    expect(find.text('How long is the trip?'), findsOneWidget);
    expect(find.text('2 days'), findsOneWidget); // six places: two days
    await t.tap(find.text('Plan it'));
    await settle(t);
    expect({
      server.on(1).toSet().containsAll(['Ada', 'Cy', 'Ed']),
    }, isNotEmpty);
    expect(
      [server.on(1).toSet(), server.on(2).toSet()],
      unorderedEquals([
        {'Ada', 'Cy', 'Ed'},
        {'Bo', 'Di', 'Flo'},
      ]),
    );
    expect(shown(t), server.on(1));
    await close(t);
  });

  testWidgets('dragging a stop changes the order, here and on the server', (
    t,
  ) async {
    await open(t);
    expect(shown(t), ['Ada', 'Cy', 'Ed']);
    final handle = find.byIcon(Icons.drag_handle_rounded);
    final drag = await t.startGesture(t.getCenter(handle.first));
    await t.pump(const Duration(milliseconds: 100));
    for (var i = 0; i < 12; i++) {
      await drag.moveBy(const Offset(0, 25));
      await t.pump(const Duration(milliseconds: 40));
    }
    await drag.up();
    await settle(t);
    expect(shown(t), ['Cy', 'Ed', 'Ada']);
    expect(server.on(1), ['Cy', 'Ed', 'Ada']);
    expect(server.on(2), ['Bo', 'Di']);
    await close(t);
  });

  testWidgets('a stop moves to another day, and Undo brings it back', (
    t,
  ) async {
    await open(t);
    await t.tap(find.byTooltip('Move Cy'));
    await settle(t);
    await t.tap(find.text('Move to Day 2'));
    await settle(t);
    expect(server.on(1), ['Ada', 'Ed']);
    expect(server.on(2), hasLength(3));
    await t.tap(find.text('Undo'));
    await settle(t);
    expect(server.on(1), ['Ada', 'Cy', 'Ed']);
    expect(server.on(2), ['Bo', 'Di']);
    await close(t);
  });

  testWidgets('what has no day waits below, and goes onto the day shown', (
    t,
  ) async {
    await open(t);
    expect(find.text('Not on a day yet'), findsOneWidget);
    await t.tap(find.text('Day 2'));
    await settle(t);
    expect(shown(t), ['Bo', 'Di']);
    await t.tap(find.byTooltip('Put Flo on Day 2'));
    await settle(t);
    expect(server.on(2), ['Bo', 'Di', 'Flo']);
    expect(find.text('Not on a day yet'), findsNothing);
    expect(find.textContaining('every place has its day'), findsOneWidget);
    await close(t);
  });

  testWidgets('taking out a day keeps its places', (t) async {
    await open(t);
    await t.tap(find.byTooltip('More'));
    await settle(t);
    await t.tap(find.text('Take out Day 1'));
    await settle(t);
    expect(server.plan!['days'], 1);
    expect(server.on(1), ['Bo', 'Di']);
    expect(find.textContaining('2 of 6 places planned'), findsOneWidget);
    await close(t);
  });

  testWidgets('changes made while one is being saved are saved too', (t) async {
    await open(t);
    server.hold = Completer();
    await t.tap(find.byTooltip('Put Flo on Day 1'));
    await t.pump(const Duration(milliseconds: 50));
    await t.tap(find.text('Add a day'));
    await t.pump(const Duration(milliseconds: 50));
    expect(server.puts, 1);
    server.hold!.complete();
    await settle(t);
    expect(server.puts, 2);
    expect(server.plan!['days'], 3);
    expect(server.on(1), contains('Flo'));
    await close(t);
  });

  testWidgets('leaving at once loses nothing', (t) async {
    await open(t);
    server.hold = Completer();
    await t.tap(find.byTooltip('Put Flo on Day 1'));
    await t.pump(const Duration(milliseconds: 50));
    await t.tap(find.text('Add a day'));
    await t.pump(const Duration(milliseconds: 50));
    await t.pumpWidget(const SizedBox());
    server.hold!.complete();
    await settle(t);
    expect(server.plan!['days'], 3);
    await close(t);
  });

  testWidgets(
    'when a friend changed it first, theirs shows and nothing is lost',
    (t) async {
      await open(t);
      server.keep({
        'days': 2,
        'start': '2027-03-01',
        'stops': [
          {'place_id': 6, 'day': 1},
        ],
      });
      await t.tap(find.byTooltip('Move Cy'));
      await settle(t);
      await t.tap(find.text('Move to Day 2'));
      await settle(t);
      expect(find.text('Someone just changed this plan.'), findsOneWidget);
      expect(shown(t), ['Flo']);
      expect(server.on(1), ['Flo']);
      await close(t);
    },
  );

  testWidgets('with no connection it says so and shows what is saved', (
    t,
  ) async {
    await open(t);
    server.online = false;
    await t.tap(find.byTooltip('Put Flo on Day 1'));
    for (var i = 0; i < 60; i++) {
      await t.pump(const Duration(milliseconds: 500));
    }
    expect(shown(t), ['Ada', 'Cy', 'Ed']);
    expect(find.text('Not on a day yet'), findsOneWidget);
    server.online = true; // so it stops trying again
    await t.pump(const Duration(minutes: 1));
    await close(t);
  });

  testWidgets('a friend stopping the plan closes it', (t) async {
    await open(t);
    server.plan = null;
    await t.pump(const Duration(seconds: 16));
    await settle(t);
    expect(find.text('This list is no longer planned by day'), findsOneWidget);
    await close(t);
  });
}
