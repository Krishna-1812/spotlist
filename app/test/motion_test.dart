// The motion widgets in ui.dart draw every frame of their animation, so an out-of-range curve input crashes
// them only on screen. These tests run each one through its whole animation, at rest and while playing.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spotlist/haptics.dart';
import 'package:spotlist/models.dart';
import 'package:spotlist/ui.dart';

Widget _host(Widget child) => MaterialApp(
  home: Scaffold(body: Center(child: child)),
);

class _Toggle extends StatefulWidget {
  const _Toggle();
  @override
  State<_Toggle> createState() => _ToggleState();
}

class _ToggleState extends State<_Toggle> {
  bool on = false;
  @override
  Widget build(BuildContext context) => SizedBox(
    width: 90,
    child: ActionTile(
      icon: Icons.favorite,
      label: 'Like',
      active: on,
      toggled: on,
      onTap: () => setState(() => on = !on),
    ),
  );
}

void main() {
  setUp(() => Haptics.enabled = false);

  testWidgets('an action tile draws at rest and through its burst', (t) async {
    await t.pumpWidget(_host(const _Toggle()));
    expect(t.takeException(), isNull);
    await t.tap(find.text('Like'));
    // every frame of the 650 ms burst, then the spring settling at exactly 1
    for (var i = 0; i < 50; i++) {
      await t.pump(const Duration(milliseconds: 16));
      expect(t.takeException(), isNull, reason: 'frame $i');
    }
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
  });

  testWidgets('a fresh pin ripples without errors', (t) async {
    final p = Place(
      id: 1,
      name: 'Test',
      type: 'restaurant',
      lat: 12.9,
      lng: 77.6,
    );
    await t.pumpWidget(
      _host(
        SizedBox(
          width: 160,
          height: 110,
          child: SpotPin(place: p, fresh: true),
        ),
      ),
    );
    for (var i = 0; i < 300; i++) {
      await t.pump(const Duration(milliseconds: 16));
      expect(t.takeException(), isNull, reason: 'frame $i');
    }
  });

  testWidgets('count-up and floaty draw every frame', (t) async {
    await t.pumpWidget(
      _host(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CountUp(value: 12, text: (n) => '$n spots'),
            const Floaty(child: Text('🧭')),
          ],
        ),
      ),
    );
    for (var i = 0; i < 200; i++) {
      await t.pump(const Duration(milliseconds: 16));
      expect(t.takeException(), isNull, reason: 'frame $i');
    }
    expect(find.text('12 spots'), findsOneWidget);
  });
}
