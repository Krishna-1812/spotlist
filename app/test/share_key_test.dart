// Saving from the share sheet without opening Spotlist: what the app hands over so that works, and noticing what
// was saved meanwhile.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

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

  // The keychain spot the app shares with the share sheet: empty until someone asks, then it keeps what it has.
  String? keychain;
  void withKeychain(String? holding) {
    keychain = holding;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('spotlist/share_inbox'),
          (c) async => c.method == 'key'
              ? keychain ??= (c.arguments as String?) ?? key
              : null,
        );
  }

  test(
    'signing in sets the share sheet up, with no first share needed',
    () async {
      withKeychain(null);
      final s = await start(token: null);
      expect(keyCalls(), isEmpty); // nobody is signed in yet
      await s.signIn('me', 'pw');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(keyCalls(), ['PUT /api/me/share-key {"key":"$key"}']);
    },
  );

  test('already signed in, every start sets it up again', () async {
    withKeychain(key);
    HttpOverrides.global =
        null; // a real little server: the app makes its own client when it starts
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final given = Completer<String>();
    server.listen((r) async {
      final body = await utf8.decoder.bind(r).join();
      if (r.uri.path == '/api/me/share-key') {
        given.complete('${r.method} $body ${r.headers.value('authorization')}');
      }
      r.response.write(r.uri.path == '/api/me' ? '{"id":1}' : '[]');
      await r.response.close();
    });
    SharedPreferences.setMockInitialValues({
      'token': 't',
      'server': 'http://127.0.0.1:${server.port}',
    });
    await AppState().init();
    expect(
      await given.future.timeout(const Duration(seconds: 5)),
      'PUT {"key":"$key"} Bearer t',
    );
  });

  test('a key from before they shared one is kept, not replaced', () async {
    final old = 'ab' * 32;
    withKeychain(null);
    final s = await start();
    await s.adoptShareKey(old);
    expect(keychain, old);
    expect(keyCalls(), ['PUT /api/me/share-key {"key":"$old"}']);
    calls.clear();
    // from now on the shared one counts, whatever else turns up
    await s.adoptShareKey('cd' * 32);
    expect(keyCalls(), ['PUT /api/me/share-key {"key":"$old"}']);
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
