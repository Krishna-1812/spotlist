// The message at the top of the screen: Undo runs once, and a message that goes away any other way settles.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spotlist/haptics.dart';
import 'package:spotlist/toaster.dart';

Widget _app({bool calm = false}) => MaterialApp(
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: calm),
    child: ToastHost(key: Toasts.host, child: child!),
  ),
  home: const Scaffold(body: SizedBox.expand()),
);

void main() {
  setUp(() => Haptics.enabled = false);

  testWidgets('tapping Undo undoes, and nothing is settled', (t) async {
    var undone = 0, settled = 0;
    await t.pumpWidget(_app());
    Toasts.show(
      'Removed Kōen',
      action: 'Undo',
      onAction: () => undone++,
      onGone: () => settled++,
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    await t.tap(find.text('Undo'));
    await t.pumpAndSettle();
    expect((undone, settled), (1, 0));
    expect(find.text('Removed Kōen'), findsNothing);
    await t.pump(const Duration(seconds: 10));
    expect((undone, settled), (1, 0));
  });

  testWidgets('left alone, it goes by itself and settles once', (t) async {
    var settled = 0;
    await t.pumpWidget(_app());
    Toasts.show('Removed Kōen', action: 'Undo', onGone: () => settled++);
    await t.pump();
    await t.pump(const Duration(seconds: 5));
    expect(find.text('Removed Kōen'), findsOneWidget);
    expect(settled, 0);
    await t.pump(const Duration(seconds: 2));
    await t.pumpAndSettle();
    expect(find.text('Removed Kōen'), findsNothing);
    expect(settled, 1);
  });

  testWidgets('a second message settles the first', (t) async {
    var first = 0, second = 0;
    await t.pumpWidget(_app());
    Toasts.show('One', action: 'Undo', onGone: () => first++);
    await t.pump(const Duration(milliseconds: 300));
    Toasts.show('Two', action: 'Undo', onGone: () => second++);
    await t.pump(const Duration(milliseconds: 500));
    expect(find.text('One'), findsNothing);
    expect(find.text('Two'), findsOneWidget);
    expect((first, second), (1, 0));
    await t.pump(const Duration(seconds: 7));
    await t.pumpAndSettle();
    expect((first, second), (1, 1));
  });

  testWidgets('it can be flicked away', (t) async {
    var settled = 0;
    await t.pumpWidget(_app());
    Toasts.show('Removed Kōen', action: 'Undo', onGone: () => settled++);
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    await t.fling(find.text('Removed Kōen'), const Offset(0, -120), 900);
    await t.pumpAndSettle();
    expect(find.text('Removed Kōen'), findsNothing);
    expect(settled, 1);
  });
}
