// Saving a friend's place from the feed: one tap, a tick at once, and a count of what you already have.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spotlist/api.dart';
import 'package:spotlist/haptics.dart';
import 'package:spotlist/offline.dart';
import 'package:spotlist/screens/friends.dart';
import 'package:spotlist/state.dart';
import 'package:spotlist/theme.dart';
import 'package:spotlist/toaster.dart';

void main() {
  setUp(() => Haptics.enabled = false);

  late List<String> copied;
  late Set<int> mine;
  Completer<void>? hold;
  late bool refuse;

  Map<String, Object?> feed() {
    Map<String, Object?> p(int id, String name) => {
      'id': id,
      'name': name,
      'type': 'cafe',
      'city': 'Bengaluru',
      'lat': 12.9 + id / 100,
      'lng': 77.6,
      'also_mine': mine.contains(id),
    };
    return {
      'kind': 'saved',
      'at': DateTime.now().millisecondsSinceEpoch / 1000 - 3600,
      'city': 'Bengaluru',
      'country': 'India',
      'friend': {'id': 9, 'display_name': 'Asha Rao', 'username': 'asha'},
      'places': [p(1, 'Toit'), p(2, 'Third Wave Coffee'), p(3, 'Koshy’s')],
      'count': 3,
      'yours_too': mine.length,
    };
  }

  Future<AppState> start(WidgetTester t, {double text = 1}) async {
    copied = [];
    mine = {2};
    hold = null;
    refuse = false;
    SharedPreferences.setMockInitialValues({});
    final s = AppState();
    final client = MockClient((r) async {
      final path = r.url.path;
      if (r.method == 'POST' && path.endsWith('/copy')) {
        copied.add(path);
        await hold?.future;
        if (refuse) return http.Response('{"detail":"Nope"}', 500);
        final id = int.parse(path.split('/')[3]);
        mine.add(id);
        return http.Response(
          jsonEncode({'id': 100 + id, 'name': 'Toit', 'type': 'cafe'}),
          200,
        );
      }
      return http.Response.bytes(
        utf8.encode(
          jsonEncode(switch (path) {
            '/api/me' => {'id': 1, 'display_name': 'Test'},
            '/api/friends' => {
              'friends': [
                {
                  'friend': {'id': 9, 'display_name': 'Asha Rao'},
                  'id': 9,
                  'display_name': 'Asha Rao',
                  'username': 'asha',
                },
              ],
              'incoming': [],
              'outgoing': [],
            },
            '/api/feed' => [feed()],
            _ => [],
          }),
        ),
        200,
      );
    });
    await s.startWith(
      Api(
        'http://test',
        token: 't',
        offline: OfflineCopy.inMemory(),
        client: client,
      ),
      await SharedPreferences.getInstance(),
    );
    await t.runAsync(() async {
      await s.refreshAll();
      await s.refreshFriends();
    });
    await t.pumpWidget(
      ChangeNotifierProvider.value(
        value: s,
        child: MaterialApp(
          theme: buildTheme(Brightness.light),
          builder: (c, child) => MediaQuery(
            data: MediaQuery.of(
              c,
            ).copyWith(textScaler: TextScaler.linear(text)),
            child: ToastHost(key: Toasts.host, child: child!),
          ),
          home: Scaffold(
            body: Consumer<AppState>(
              builder: (c, s, _) => CustomScrollView(slivers: friendsTab(c, s)),
            ),
          ),
        ),
      ),
    );
    await t.pump(const Duration(seconds: 1));
    return s;
  }

  testWidgets('what is already yours is ticked and counted', (t) async {
    await start(t);
    expect(find.text('You have 1 of these'), findsOneWidget);
    expect(
      find.bySemanticsLabel('Third Wave Coffee is on your map'),
      findsOneWidget,
    );
    expect(find.bySemanticsLabel('Save Toit to my map'), findsOneWidget);
  });

  testWidgets('one tap saves it, once, and ticks it', (t) async {
    await start(t);
    hold = Completer();
    final button = find.bySemanticsLabel('Save Toit to my map');
    expect(t.getSize(button).shortestSide, greaterThanOrEqualTo(44));
    await t.tap(button);
    await t.pump();
    await t.tap(find.bySemanticsLabel('Saving Toit'), warnIfMissed: false);
    await t.pump();
    expect(copied, ['/api/places/1/copy']); // a second tap doesn't save twice
    hold!.complete();
    await t.pump(const Duration(milliseconds: 100));
    await t.pump(const Duration(milliseconds: 600));
    expect(find.bySemanticsLabel('Toit is on your map'), findsOneWidget);
    expect(find.text('You have 2 of these'), findsOneWidget);
    expect(find.text('Toit is on your map now'), findsOneWidget);
    // the feed has loaded again by now and says so itself: still 2, not 3
    await t.pump(const Duration(seconds: 1));
    expect(find.text('You have 2 of these'), findsOneWidget);
    await t.pump(const Duration(seconds: 10));
  });

  testWidgets('if it could not be saved, the button is back', (t) async {
    await start(t);
    refuse = true;
    await t.tap(find.bySemanticsLabel('Save Toit to my map'));
    await t.pump(const Duration(milliseconds: 100));
    await t.pump(const Duration(milliseconds: 600));
    expect(find.bySemanticsLabel('Save Toit to my map'), findsOneWidget);
    expect(find.text('You have 1 of these'), findsOneWidget);
    await t.pump(const Duration(seconds: 10));
  });

  testWidgets('fits with the largest text', (t) async {
    t.view.physicalSize = const Size(320, 700) * 3;
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await start(t, text: 2);
    expect(t.takeException(), isNull);
    expect(find.text('You have 1 of these'), findsOneWidget);
  });
}
