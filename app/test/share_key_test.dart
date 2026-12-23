// Saving from the share sheet without opening Spotlist: what the app hands over so that works, and noticing what
// was saved meanwhile.
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spotlist/api.dart';
import 'package:spotlist/offline.dart';
import 'package:spotlist/share_inbox.dart';
import 'package:spotlist/state.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const key = '0123456789abcdef0123456789abcdef';
  late List<String> calls;
  late List<Map<String, Object?>> links;

  Future<AppState> start({String? token = 't'}) async {
    calls = [];
    links = [];
    SharedPreferences.setMockInitialValues({});
    final s = AppState();
    await s.startWith(
      Api(
        'http://test',
        token: token,
        offline: OfflineCopy.inMemory(),
        client: MockClient((r) async {
          calls.add(
            '${r.method} ${r.url.path}${r.body.isEmpty ? '' : ' ${r.body}'}',
          );
          return http.Response(
            jsonEncode(switch (r.url.path) {
              '/api/me' => {'id': 1, 'display_name': 'Test'},
              '/api/auth/login' => {'token': 'new'},
              '/api/links' => links,
              _ => [],
            }),
            200,
          );
        }),
      ),
      await SharedPreferences.getInstance(),
    );
    return s;
  }

  Iterable<String> keyCalls() => calls.where((c) => c.contains('share-key'));

  test('the key goes to the server, and again after signing in', () async {
    final s = await start();
    await s.adoptShareKey(' $key ');
    expect(keyCalls(), ['PUT /api/me/share-key {"key":"$key"}']);
    await s.signOut();
    calls.clear();
    await s.signIn('me', 'pw');
    await Future<void>.delayed(Duration.zero);
    expect(keyCalls(), hasLength(1));
  });

  test('signed out, it waits for a sign-in; nonsense is ignored', () async {
    final s = await start(token: null);
    await s.adoptShareKey('short');
    await s.adoptShareKey('x' * 200);
    await s.adoptShareKey(key);
    expect(calls, isEmpty);
    await s.signIn('me', 'pw');
    await Future<void>.delayed(Duration.zero);
    expect(keyCalls(), ['PUT /api/me/share-key {"key":"$key"}']);
  });

  test('back within a minute, a link saved meanwhile is picked up', () async {
    final s = await start();
    await s.refreshAll();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    calls.clear();
    await s.refreshIfStale();
    expect(calls, ['GET /api/links']); // nothing new: one light look
    links = [
      {
        'id': 5,
        'url': 'https://www.instagram.com/reel/a/',
        'kind': 'instagram',
        'status': 'done',
        'created_at': 1,
        'places': <Object>[],
      },
    ];
    calls.clear();
    await s.refreshIfStale();
    expect(s.links.map((l) => l.id), [5]);
    expect(calls, contains('GET /api/places'));
  });

  test(
    'a key in a link is believed only when the share sheet left it',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      var marker = false;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('spotlist/share_inbox'),
            (c) async => {'pending': marker, 'changeCount': 3},
          );
      expect(await ShareInbox.leftSomething(), isFalse);
      marker = true;
      expect(await ShareInbox.leftSomething(), isTrue);
      await ShareInbox.markHandled(); // the link itself was dealt with first
      expect(await ShareInbox.leftSomething(), isTrue);
    },
  );
}
