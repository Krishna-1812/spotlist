import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:spotlist/screens/onboarding.dart';
import 'package:spotlist/state.dart';
import 'package:spotlist/theme.dart';

void main() {
  testWidgets('coming back from sign-in shows the welcome page they left', (
    t,
  ) async {
    t.view.physicalSize = const Size(393, 852);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => AppState(),
        child: MaterialApp(
          theme: buildTheme(Brightness.light),
          home: const OnboardingScreen(),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 8; i++) {
        await t.pump(const Duration(milliseconds: 150));
      }
    }

    await settle();
    for (var i = 0; i < 2; i++) {
      await t.tap(find.text('Next'));
      await settle();
    }
    expect(find.text('Plan it with friends'), findsOneWidget);
    await t.tap(find.text('Get started'));
    await settle();
    expect(find.text('Continue with email'), findsOneWidget);
    await t.tap(find.byIcon(Icons.arrow_back_rounded).first);
    await settle();
    expect(find.text('Plan it with friends'), findsOneWidget);
    expect(find.text('Get started'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });
}
