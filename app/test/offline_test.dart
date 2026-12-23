// What the phone remembers when there's no signal: plain reads come back from its own copy, everything else says
// plainly that it couldn't connect, and nothing crosses from one account to another.
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:spotlist/api.dart';
import 'package:spotlist/offline.dart';

void main() {
  late bool online;
  late int status;
  late String body;
  late OfflineCopy copy;
  late List<bool> reached;

  Api make(String? token) => Api(
    'http://test',
    token: token,
    offline: copy,
    client: MockClient((r) async {
      if (!online) throw const SocketException('no network');
      return http.Response(
        body,
        status,
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
    }),
  )..onReach = reached.add;

  setUp(() {
    online = true;
    status = 200;
    body = '[{"id":1,"name":"Café Ōku","type":"cafe"}]';
    copy = OfflineCopy.inMemory();
    reached = [];
  });

  test('places read once are there again without a signal', () async {
    final api = make('t');
    expect((await api.places()).single.name, 'Café Ōku');
    online = false;
    expect((await api.places()).single.name, 'Café Ōku');
    expect(reached, [true, false]);
  });

  test('with nothing remembered, no signal is a plain message', () async {
    online = false;
    await expectLater(
      make('t').places(),
      throwsA(
        isA<ApiException>()
            .having((e) => e.status, 'status', 0)
            .having((e) => e.message, 'message', isNot(contains('Socket'))),
      ),
    );
  });

  test('a server error is not papered over with old data', () async {
    final api = make('t');
    await api.places();
    status = 500;
    body = 'oops';
    await expectLater(api.places(), throwsA(isA<ApiException>()));
  });

  test('something deleted elsewhere is forgotten here too', () async {
    final api = make('t');
    body = '{"id":7,"name":"Gone","type":"cafe"}';
    await api.place(7);
    status = 404;
    body = '{"detail":"Not found"}';
    await expectLater(api.place(7), throwsA(isA<ApiException>()));
    expect(await copy.read('/api/places/7'), isNull);
  });

  test('an answer that lands after signing out is not kept', () async {
    final late = Completer<http.Response>();
    final api = Api(
      'http://test',
      token: 'first',
      offline: copy,
      client: MockClient((_) => late.future),
    );
    final asked = api.places();
    api.token = null;
    late.complete(http.Response('[]', 200));
    await asked;
    expect(await copy.read('/api/places'), isNull);
  });

  test('searches, chats and sign-in are never kept', () {
    for (final p in [
      '/api/search',
      '/api/chats',
      '/api/chats/3',
      '/api/auth/options',
      '/api/imports/4',
      '/api/polls/2',
    ]) {
      expect(OfflineCopy.keeps(p), isFalse, reason: p);
    }
    expect(OfflineCopy.keeps('/api/places/12'), isTrue);
  });
}
