import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spotlist/haptics.dart';
import 'package:spotlist/screens/ask.dart';
import 'package:spotlist/screens/collections.dart';

void main() {
  setUp(() => Haptics.enabled = false);

  test('an invite works as a code, a page link or an app link', () {
    expect(inviteCodeFrom('abc_DEF-12'), 'abc_DEF-12');
    expect(inviteCodeFrom('  abc_DEF-12 '), 'abc_DEF-12');
    expect(
      inviteCodeFrom(
        'https://server-production-124c3b40.up.railway.app/i/abc_DEF-12',
      ),
      'abc_DEF-12',
    );
    expect(inviteCodeFrom('https://x.app/i/abc_DEF-12/'), 'abc_DEF-12');
    expect(inviteCodeFrom('spotlist://join/abc_DEF-12'), 'abc_DEF-12');
  });

  test('half-written place chips and bold never show as raw marks', () {
    expect(answerShown('Try [[12|Balaji Chole'), 'Try ');
    expect(answerShown('Try [[12|Balaji]] now'), 'Try [[12|Balaji]] now');
    expect(answerShown('It is **really'), 'It is ');
    expect(answerShown('It is **really** good'), 'It is **really** good');
    expect(answerShown('[[1|A]] and [[2|B'), '[[1|A]] and ');
  });

  test('answers read aloud or copied are plain words', () {
    expect(
      plainAnswer('Go to [[12|Harima]] for **otoro**.\n• Then [[4|Balaji]]'),
      'Go to Harima for otoro.\nThen Balaji',
    );
  });

  testWidgets('the Ask mark spins without errors', (t) async {
    await t.pumpWidget(
      const MaterialApp(
        home: Center(child: AskSpark(size: 40, spinning: true, glow: true)),
      ),
    );
    for (var i = 0; i < 120; i++) {
      await t.pump(const Duration(milliseconds: 16));
    }
    await t.pumpWidget(
      const MaterialApp(home: Center(child: AskSpark(size: 40))),
    );
    await t.pump(const Duration(milliseconds: 16));
    expect(t.takeException(), isNull);
  });
}
