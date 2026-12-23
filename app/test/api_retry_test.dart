import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:spotlist/api.dart';

/// A server that drops the connection the first [drops] times it's asked, as a server does when it closes a
/// kept-alive connection just as the app reuses it, then answers.
Future<(HttpServer, List<String>)> flaky({int drops = 1}) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final seen = <String>[];
  server.listen((req) async {
    seen.add(req.method);
    if (seen.length <= drops) {
      (await req.response.detachSocket(writeHeaders: false)).destroy();
      return;
    }
    req.response
      ..headers.contentType = ContentType.json
      ..write(jsonEncode({'ok': true, 'id': 1, 'title': 'x'}));
    await req.response.close();
  });
  return (server, seen);
}

void main() {
  // these tests talk to a real (local) server; the test setup otherwise answers every request itself
  setUpAll(() => HttpOverrides.global = null);

  test(
    'a read that meets a dropped connection is sent again, not shown as offline',
    () async {
      final (server, seen) = await flaky();
      final api = Api('http://127.0.0.1:${server.port}');
      expect(await api.health(), containsPair('ok', true));
      expect(seen, ['GET', 'GET']);
      await server.close(force: true);
    },
  );

  test('something that would be made twice is not sent again', () async {
    final (server, seen) = await flaky();
    final api = Api('http://127.0.0.1:${server.port}');
    await expectLater(
      api.createCollection('Goa'),
      throwsA(isA<ApiException>()),
    );
    expect(seen, ['POST']);
    await server.close(force: true);
  });

  test('gives up after three tries', () async {
    final (server, seen) = await flaky(drops: 5);
    final api = Api('http://127.0.0.1:${server.port}');
    await expectLater(api.health(), throwsA(isA<ApiException>()));
    expect(seen, ['GET', 'GET', 'GET']);
    await server.close(force: true);
  });
}
