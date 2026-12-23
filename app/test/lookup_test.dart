// Looking a place up as you type: it waits for a pause, never shows an older answer, and says when it failed.
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spotlist/models.dart';
import 'package:spotlist/screens/search.dart';

SearchHit _hit(String name) =>
    SearchHit(name, '', '', '', '', 'osm', name, '', 1, 1);

void main() {
  test('it waits for a pause and needs three letters', () {
    fakeAsync((a) {
      final asked = <String>[];
      final l = MapLookup((q) async {
        asked.add(q);
        return [_hit(q)];
      });
      l.typed('ko');
      a.elapse(const Duration(seconds: 2));
      expect(asked, isEmpty);
      l.typed('koe');
      a.elapse(const Duration(milliseconds: 200));
      l.typed('koen');
      a.elapse(const Duration(seconds: 1));
      expect(asked, ['koen']);
      expect(l.hits.single.name, 'koen');
      expect(l.looking, isFalse);
    });
  });

  test('a slow old answer never replaces a newer one', () {
    fakeAsync((a) {
      final waiting = <String, Completer<List<SearchHit>>>{};
      final l = MapLookup((q) => (waiting[q] = Completer()).future);
      l.typed('ramen');
      a.elapse(const Duration(seconds: 1));
      l.typed('ramen shibuya');
      a.elapse(const Duration(seconds: 1));
      waiting['ramen shibuya']!.complete([_hit('new')]);
      a.flushMicrotasks();
      waiting['ramen']!.complete([_hit('old')]);
      a.flushMicrotasks();
      expect(l.hits.single.name, 'new');
    });
  });

  test('a failed search is not "no results", and can be tried again', () {
    fakeAsync((a) {
      var fail = true;
      final l = MapLookup((q) async {
        if (fail) throw TimeoutException('slow');
        return [_hit(q)];
      });
      l.typed('koen');
      a.elapse(const Duration(seconds: 1));
      expect(l.error, isNotNull);
      expect(l.nothing, isFalse);
      fail = false;
      l.now();
      a.flushMicrotasks();
      expect(l.error, isNull);
      expect(l.hits, hasLength(1));
    });
  });

  test('closing the page while it looks is harmless', () {
    fakeAsync((a) {
      final c = Completer<List<SearchHit>>();
      final l = MapLookup((_) => c.future);
      l.typed('koen');
      a.elapse(const Duration(seconds: 1));
      l.dispose();
      c.complete([]);
      a.flushMicrotasks();
    });
  });
}
