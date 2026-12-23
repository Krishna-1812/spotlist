// Agreeing to the terms, reporting, blocking, and what a suspended person sees.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:provider/provider.dart';
import 'package:spotlist/api.dart';
import 'package:spotlist/haptics.dart';
import 'package:spotlist/main.dart';
import 'package:spotlist/models.dart';
import 'package:spotlist/offline.dart';
import 'package:spotlist/screens/auth.dart';
import 'package:spotlist/screens/friends.dart';
import 'package:spotlist/screens/safety.dart';
import 'package:spotlist/state.dart';
import 'package:spotlist/theme.dart';
import 'package:spotlist/toaster.dart';

void main() {
  setUp(() => Haptics.enabled = false);

  late List<(String, String, Map<String, dynamic>)> sent;
  Object?
  termsOk; // what the server says about me: true, false, or nothing at all
  String? hold; // suspended, with these words

  Future<AppState> start({String? token = 't'}) async {
    sent = [];
    SharedPreferences.setMockInitialValues({});
    final s = AppState();
    final client = MockClient((r) async {
      final path = r.url.path;
      if (r.method != 'GET') {
        sent.add((
          r.method,
          path,
          r.body.isEmpty ? {} : jsonDecode(r.body) as Map<String, dynamic>,
        ));
      }
      if (hold != null && path != '/api/auth/options') {
        return http.Response(jsonEncode({'detail': hold}), 403);
      }
      if (path == '/api/me/terms') termsOk = true;
      if (path.startsWith('/api/blocks/')) return http.Response('', 204);
      return http.Response.bytes(
        utf8.encode(
          jsonEncode(switch (path) {
            '/api/auth/register' || '/api/auth/signup' => {'token': 'new'},
            '/api/auth/options' => {'email_codes': false},
            '/api/me' || '/api/me/terms' => {
              'id': 1,
              'display_name': 'Test',
              if (termsOk != null) 'terms_ok': termsOk,
            },
            '/api/blocks' => [
              {'id': 9, 'display_name': 'Asha Rao', 'username': 'asha'},
            ],
            '/api/friends' => {
              'code': 'ME1',
              'friends': [],
              'incoming': [
                {'id': 9, 'display_name': 'Asha Rao', 'username': 'asha'},
              ],
              'outgoing': [],
            },
            _ => [],
          }),
        ),
        200,
      );
    });
    await s.startWith(
      Api(
        'http://test',
        token: token,
        offline: OfflineCopy.inMemory(),
        client: client,
      ),
      await SharedPreferences.getInstance(),
    );
    return s;
  }

  Widget app(AppState s, Widget home) => ChangeNotifierProvider.value(
    value: s,
    child: MaterialApp(
      theme: buildTheme(Brightness.light),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: true),
        child: ToastHost(key: Toasts.host, child: child!),
      ),
      home: home,
    ),
  );

  Future<void> settle(WidgetTester t) async {
    for (var i = 0; i < 6; i++) {
      await t.pump(const Duration(milliseconds: 200));
    }
  }

  Future<void> tall(WidgetTester t) async {
    t.view.physicalSize = const Size(393, 1400) * 3;
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
  }

  setUp(() {
    termsOk = true;
    hold = null;
  });

  Finder box() => find.byType(Checkbox);
  Iterable<Map<String, dynamic>> bodies(String path) =>
      sent.where((e) => e.$2 == path).map((e) => e.$3);

  testWidgets('no account is made until the box is ticked', (t) async {
    await tall(t);
    final s = await start(token: null);
    await t.pumpWidget(app(s, const AuthView()));
    await settle(t);
    await t.tap(find.text('Continue with email'));
    await settle(t);
    final fields = find.byType(TextField);
    await t.enterText(fields.at(0), 'Asha');
    await t.enterText(fields.at(1), 'asha@example.com');
    await t.enterText(fields.at(2), 'a-long-password');
    expect(t.widget<Checkbox>(box()).value, isFalse);
    await t.tap(find.text('Create account').last);
    await settle(t);
    expect(find.text('Tick the box to agree first'), findsOneWidget);
    expect(bodies('/api/auth/signup'), isEmpty);

    await t.tap(box());
    await settle(t);
    expect(find.text('Tick the box to agree first'), findsNothing);
    await t.tap(find.text('Create account').last);
    await settle(t);
    expect(bodies('/api/auth/signup').single['accept_terms'], isTrue);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 20));
  });

  testWidgets('skipping for now asks for the same tick', (t) async {
    await tall(t);
    final s = await start(token: null);
    await t.pumpWidget(app(s, const AuthView()));
    await settle(t);
    await t.tap(find.text('Skip for now'));
    await settle(t);
    await t.enterText(find.byType(TextField), 'Asha');
    await t.tap(find.text('Start saving'));
    await settle(t);
    expect(bodies('/api/auth/register'), isEmpty);
    await t.tap(box());
    await settle(t);
    await t.tap(find.text('Start saving'));
    await settle(t);
    expect(bodies('/api/auth/register').single['accept_terms'], isTrue);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 20));
  });

  testWidgets('signing in to an account does not ask', (t) async {
    await tall(t);
    final s = await start(token: null);
    await t.pumpWidget(app(s, const AuthView(signIn: true)));
    await settle(t);
    await t.tap(find.text('Continue with email'));
    await settle(t);
    expect(box(), findsNothing);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 20));
  });

  testWidgets('an account that has not agreed is asked once, over everything', (
    t,
  ) async {
    await tall(t);
    termsOk = false;
    final s = await start();
    await t.pumpWidget(
      ChangeNotifierProvider.value(value: s, child: const SpotlistApp()),
    );
    await t.runAsync(s.refreshAll);
    await settle(t);
    expect(find.byType(TermsGate), findsOneWidget);
    await t.tap(find.text('Agree and carry on'));
    await settle(t);
    expect(bodies('/api/me/terms'), isEmpty, reason: 'the box was not ticked');
    await t.tap(box());
    await settle(t);
    await t.tap(find.text('Agree and carry on'));
    await settle(t);
    expect(bodies('/api/me/terms'), hasLength(1));
    expect(find.byType(TermsGate), findsNothing);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 20));
  });

  test('a server from before the terms does not lock anyone out', () async {
    termsOk = null;
    final s = await start();
    await s.refreshAll();
    expect(s.me, isNotNull);
    expect(s.mustAgree, isFalse);
  });

  testWidgets('a suspended person sees why, and can still leave', (t) async {
    await tall(t);
    hold = "This account was suspended for breaking Spotlist's terms.";
    final s = await start();
    await t.pumpWidget(
      ChangeNotifierProvider.value(value: s, child: const SpotlistApp()),
    );
    await t.runAsync(s.refreshAll);
    await settle(t);
    expect(find.text(hold!), findsOneWidget);
    expect(find.text('Delete my account'), findsOneWidget);
    // lifted: the app comes back by itself on the next look
    hold = null;
    await t.runAsync(s.refreshAll);
    await settle(t);
    expect(find.byType(SuspendedScreen), findsNothing);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 20));
  });

  testWidgets('a report needs a reason, and can block as well', (t) async {
    await tall(t);
    final s = await start();
    bool? blocked;
    await t.pumpWidget(
      app(
        s,
        Builder(
          builder: (c) => Scaffold(
            body: TextButton(
              onPressed: () async => blocked = await showReport(
                c,
                Reported.person,
                9,
                what: 'Asha Rao',
                person: const PersonRef(9, 'Asha Rao'),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await settle(t);
    expect(find.text('Wrong or offensive answer'), findsNothing);
    await t.tap(find.text('Send report'));
    await settle(t);
    expect(find.text("Pick what's wrong first"), findsOneWidget);
    expect(sent, isEmpty);
    await t.tap(find.text('Spam or a scam'));
    await t.enterText(find.byType(TextField), '  sells things  ');
    await t.tap(find.text('Block Asha too'));
    await settle(t);
    await t.tap(find.text('Send report'));
    await settle(t);
    expect(bodies('/api/reports').single, {
      'kind': 'person',
      'id': 9,
      'reason': 'spam',
      'note': 'sells things',
    });
    expect(sent.map((e) => (e.$1, e.$2)), contains(('PUT', '/api/blocks/9')));
    expect(blocked, isTrue);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 20));
  });

  testWidgets('someone asking to be friends can be blocked right there', (
    t,
  ) async {
    await tall(t);
    final s = await start();
    await t.runAsync(s.refreshAll);
    await t.runAsync(s.refreshFriends);
    await t.pumpWidget(
      app(
        s,
        Scaffold(
          body: Builder(
            builder: (c) => CustomScrollView(slivers: friendsTab(c, s)),
          ),
        ),
      ),
    );
    await settle(t);
    await t.tap(find.byTooltip('More about Asha'));
    await settle(t);
    expect(find.text('Report Asha'), findsOneWidget);
    await t.tap(find.text('Block Asha'));
    await settle(t);
    expect(sent, isEmpty, reason: 'asks first');
    await t.tap(find.text('Block'));
    await settle(t);
    expect(sent.map((e) => (e.$1, e.$2)), [('PUT', '/api/blocks/9')]);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 20));
  });

  testWidgets('blocked people can be let back in', (t) async {
    await tall(t);
    final s = await start();
    await t.pumpWidget(app(s, const BlockedScreen()));
    await settle(t);
    await t.tap(find.text('Unblock'));
    await settle(t);
    expect(sent.map((e) => (e.$1, e.$2)), [('DELETE', '/api/blocks/9')]);
    expect(find.text('Nobody here'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump(const Duration(seconds: 20));
  });
}
