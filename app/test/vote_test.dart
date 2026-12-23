// A tick on the vote screen is a vote: it sends itself, quick ticks travel together, and one that can't be sent
// goes back to what the server has.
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
import 'package:spotlist/screens/vote.dart';
import 'package:spotlist/state.dart';
import 'package:spotlist/toaster.dart';

void main() {
  late List<List<int>> sent;
  late List<int> mine;
  late bool refuse;

  Future<void> open(WidgetTester t) async {
    sent = [];
    mine = [];
    refuse = false;
    t.view.physicalSize = const Size(1179, 2556);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    SharedPreferences.setMockInitialValues({});
    final s = AppState();
    final api = Api(
      'http://test',
      token: 't',
      offline: OfflineCopy.inMemory(),
      client: MockClient((r) async {
        if (r.url.path == '/api/polls/5/vote') {
          if (refuse) {
            return http.Response('{"detail":"This vote is closed"}', 409);
          }
          mine = (jsonDecode(r.body)['choices'] as List).cast<int>();
          sent.add(mine);
        } else if (r.url.path != '/api/polls/5') {
          return http.Response('[]', 200);
        }
        return http.Response(
          jsonEncode({
            'id': 5,
            'code': 'abc',
            'title': 'Where to eat?',
            'closes_at': DateTime.now().millisecondsSinceEpoch / 1000 + 86400,
            'voters': mine.isEmpty ? 0 : 1,
            'my_picks': mine,
            'options': [
              for (var i = 0; i < 3; i++)
                {
                  'idx': i,
                  'name': 'Spot $i',
                  'type': 'cafe',
                  'votes': mine.contains(i) ? 1 : 0,
                },
            ],
          }),
          200,
        );
      }),
    );
    await s.startWith(api, await SharedPreferences.getInstance());
    await t.pumpWidget(
      ChangeNotifierProvider.value(
        value: s,
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: true),
            child: ToastHost(key: Toasts.host, child: child!),
          ),
          home: const VoteScreen(pollId: 5),
        ),
      ),
    );
    await t.pump(const Duration(milliseconds: 300));
    await t.pump(const Duration(milliseconds: 600));
  }

  setUp(() => Haptics.enabled = false);

  testWidgets('ticks send themselves, together', (t) async {
    await open(t);
    expect(find.text("You haven't voted yet"), findsOneWidget);
    await t.tap(find.text('Spot 0'));
    await t.pump(const Duration(milliseconds: 200));
    await t.tap(find.text('Spot 2'));
    await t.pump(const Duration(milliseconds: 300));
    expect(sent, isEmpty);
    await t.pump(const Duration(milliseconds: 600));
    await t.pump(const Duration(milliseconds: 400));
    expect(sent.single.toSet(), {0, 2});
    expect(find.text('Your votes are in'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump();
  });

  testWidgets('leaving at once still counts the tick', (t) async {
    await open(t);
    await t.tap(find.text('Spot 1'));
    await t.pump(const Duration(milliseconds: 50));
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(milliseconds: 100));
    expect(sent, [
      [1],
    ]);
  });

  testWidgets('a tick that is refused goes back', (t) async {
    await open(t);
    refuse = true;
    await t.tap(find.text('Spot 1'));
    await t.pump(const Duration(seconds: 1));
    await t.pump(const Duration(milliseconds: 400));
    expect(find.text("You haven't voted yet"), findsOneWidget);
    expect(find.textContaining('closed'), findsWidgets);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 7));
  });
}
