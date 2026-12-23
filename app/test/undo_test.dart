// Removing a place: gone from the screen at once, deleted on the server only when Undo is off the table, and kept
// for later when there's no signal.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spotlist/api.dart';
import 'package:spotlist/haptics.dart';
import 'package:spotlist/models.dart';
import 'package:spotlist/offline.dart';
import 'package:spotlist/state.dart';
import 'package:spotlist/toaster.dart';

Place _p(int id) =>
    Place(id: id, name: 'P$id', type: 'cafe', lat: 1.0 * id, lng: 1);

void main() {
  late List<String> deleted;
  late bool online;

  Future<AppState> start(WidgetTester t) async {
    deleted = [];
    online = true;
    SharedPreferences.setMockInitialValues({});
    final s = AppState();
    final api = Api(
      'http://test',
      token: 't',
      offline: OfflineCopy.inMemory(),
      client: MockClient((r) async {
        if (!online) throw const SocketException('no network');
        if (r.method == 'DELETE') deleted.add(r.url.path);
        return http.Response(
          r.url.path == '/api/me' ? '{"id":1,"display_name":"Test"}' : '[]',
          200,
        );
      }),
    );
    await s.startWith(api, await SharedPreferences.getInstance());
    s.places = [_p(1), _p(2), _p(3)];
    await t.pumpWidget(
      MaterialApp(
        builder: (_, child) => ToastHost(key: Toasts.host, child: child!),
        home: const Scaffold(body: SizedBox.expand()),
      ),
    );
    return s;
  }

  setUp(() => Haptics.enabled = false);

  testWidgets('Undo puts it back where it was and tells the server nothing', (
    t,
  ) async {
    final s = await start(t);
    s.removePlaceWithUndo(s.places[1]);
    expect(s.places.map((p) => p.id), [1, 3]);
    await t.pump();
    await t.pump(const Duration(milliseconds: 600));
    await t.tap(find.text('Undo'));
    await t.pumpAndSettle();
    expect(s.places.map((p) => p.id), [1, 2, 3]);
    await t.pump(const Duration(seconds: 10));
    expect(deleted, isEmpty);
  });

  testWidgets('left alone, it is deleted once', (t) async {
    final s = await start(t);
    s.removePlaceWithUndo(s.places[1]);
    await t.pump();
    expect(deleted, isEmpty);
    await t.pump(const Duration(seconds: 7));
    await t.pumpAndSettle();
    expect(deleted, ['/api/places/2']);
  });

  testWidgets('putting the app away makes it final', (t) async {
    final s = await start(t);
    s.removePlaceWithUndo(s.places[0]);
    await t.pump();
    await s.settleRemovals();
    expect(deleted, ['/api/places/1']);
    await t.pump(const Duration(seconds: 7));
    await t.pumpAndSettle();
    expect(deleted, ['/api/places/1']);
  });

  testWidgets('with no signal it stays gone and is sent later', (t) async {
    final s = await start(t);
    online = false;
    s.removePlaceWithUndo(s.places[0]);
    await t.pump(const Duration(seconds: 7));
    await t.pumpAndSettle();
    expect(s.places.map((p) => p.id), [2, 3]);
    expect(deleted, isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('pending_removals'), ['1']);
    online = true;
    await s.settleRemovals();
    expect(deleted, ['/api/places/1']);
    expect(prefs.getStringList('pending_removals'), isEmpty);
  });
}
