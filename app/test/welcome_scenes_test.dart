// The welcome pictures draw every frame of their entrance; an out-of-range curve input would only crash
// on screen. These run each one through its whole entrance, in light and dark, and with reduced motion.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:spotlist/screens/welcome_scenes.dart';
import 'package:spotlist/theme.dart';

Widget _host(
  Widget child, {
  Brightness b = Brightness.light,
  bool still = false,
}) => MaterialApp(
  theme: buildTheme(b),
  home: MediaQuery(
    data: MediaQueryData(disableAnimations: still),
    child: Scaffold(body: Center(child: child)),
  ),
);

void main() {
  for (final b in Brightness.values) {
    for (var i = 0; i < 3; i++) {
      testWidgets('welcome scene $i draws through its entrance (${b.name})', (
        t,
      ) async {
        await t.pumpWidget(_host(WelcomeScene(index: i), b: b));
        // the fonts load from the app's assets; let that finish so it can't land after the test
        await t.runAsync(GoogleFonts.pendingFonts);
        for (var f = 0; f < 150; f++) {
          await t.pump(const Duration(milliseconds: 16));
          expect(t.takeException(), isNull, reason: 'frame $f');
        }
        // and keeps moving, gently, after it
        await t.pump(const Duration(seconds: 3));
        expect(t.takeException(), isNull);
        // let the frame the font loader asks for run before the test ends
        await t.pumpWidget(const SizedBox());
        await t.pump();
      });
    }
  }

  testWidgets('with reduced motion the scenes show at once', (t) async {
    for (var i = 0; i < 3; i++) {
      await t.pumpWidget(
        _host(WelcomeScene(key: ValueKey(i), index: i), still: true),
      );
      expect(t.takeException(), isNull);
      await t.pump(const Duration(seconds: 5));
      expect(t.takeException(), isNull);
    }
    // the join code is already typed out
    expect(find.textContaining('K7Q 2M4', findRichText: true), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump();
  });

  testWidgets('the map counts every pin once they have landed', (t) async {
    await t.pumpWidget(_host(const WelcomeScene(index: 1), still: true));
    expect(find.text('4 places found'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump();
  });
}
