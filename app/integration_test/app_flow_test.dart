// Drives Spotlist the way a new person would, on a real device or emulator, against a throwaway local server
// (never the live one): welcome pages, a new account, saving a Google Maps link, the place on the map, a new
// list, Settings, then deleting the account. Screenshots are taken at each step.
//
// Run (the server must be running, see app/tool/ci/start_test_server.sh):
//   flutter drive --driver=test_driver/integration_test.dart --target=integration_test/app_flow_test.dart \
//     --dart-define=SPOTLIST_SERVER=http://10.0.2.2:8787   # Android emulator; iPhone simulator: http://127.0.0.1:8787
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator_platform_interface/geolocator_platform_interface.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spotlist/main.dart' as app;

// A Google Maps link with the place's name and pin in it, so it needs no redirect to read.
const mapsLink =
    'https://www.google.com/maps/place/Eiffel+Tower/@48.8583701,2.2944813,17z';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  var surfaceReady = false;

  Future<void> shot(WidgetTester t, String name) async {
    // Screenshots need the mobile plugin.
    if (!(Platform.isAndroid || Platform.isIOS)) return;
    if (Platform.isAndroid && !surfaceReady) {
      await binding.convertFlutterSurfaceToImage();
      surfaceReady = true;
    }
    await t.pump();
    await binding.takeScreenshot(name);
  }

  // The welcome page animates forever, so pumpAndSettle would never return: pump for a while instead.
  Future<void> wait(WidgetTester t, [int ms = 700]) async {
    for (var left = ms; left > 0; left -= 50) {
      await t.pump(const Duration(milliseconds: 50));
    }
  }

  Future<void> waitFor(
    WidgetTester t,
    Finder f, {
    int seconds = 30,
    String? what,
  }) async {
    final end = DateTime.now().add(Duration(seconds: seconds));
    while (DateTime.now().isBefore(end)) {
      await t.pump(const Duration(milliseconds: 100));
      if (f.evaluate().isNotEmpty) return;
    }
    fail(
      'Timed out after ${seconds}s waiting for ${what ?? f.describeMatch(Plurality.one)}',
    );
  }

  Future<void> tapText(WidgetTester t, String text) async {
    final f = find.text(text);
    await waitFor(t, f, what: '"$text"');
    await t.ensureVisible(f.first);
    await wait(t, 300);
    // On a slow emulator the keyboard can arrive late and push a dialog up under the finger; tap once the
    // target has stayed put for a few frames.
    var at = t.getCenter(f.first);
    for (var steady = 0, i = 0; steady < 3 && i < 50; i++) {
      await t.pump(const Duration(milliseconds: 150));
      final now = t.getCenter(f.first);
      steady = (now - at).distance < 1 ? steady + 1 : 0;
      at = now;
    }
    await t.tap(f.first);
    await wait(t);
  }

  // Desktop runs (a quick check without a phone) have no share-to-app plugin: answer its calls with "nothing
  // shared". Phones use the real plugin.
  void fakeSharePluginOnDesktop(WidgetTester t) {
    if (Platform.isAndroid || Platform.isIOS) return;
    final m = t.binding.defaultBinaryMessenger;
    m.setMockMethodCallHandler(
      const MethodChannel('receive_sharing_intent/messages'),
      (call) async => null,
    );
    m.setMockStreamHandler(
      const EventChannel('receive_sharing_intent/events-media'),
      MockStreamHandler.inline(onListen: (args, sink) {}),
    );
    // No location service on a desktop test machine: behave as a phone with location turned off.
    GeolocatorPlatform.instance = _NoLocation();
  }

  testWidgets(
    'a new person can sign up, save a place, make a list and delete their account',
    (t) async {
      fakeSharePluginOnDesktop(t);
      (await SharedPreferences.getInstance())
          .clear(); // start as a fresh install, even on a reused device
      app.main(); // returns void; it finishes start-up on its own
      await waitFor(
        t,
        find.text('Get started'),
        seconds: 40,
        what: 'the welcome page',
      );
      await wait(t, 1500);
      await shot(t, '01-welcome');
      // the welcome page moves on to its next picture by itself
      await wait(t, 4500);
      await shot(t, '02-welcome-later');
      await tapText(t, 'Get started');

      // someone new writes their name on a passport, and that's the whole sign-up
      await waitFor(t, find.text('Start saving'), what: 'the passport');
      await wait(t, 800);
      await shot(t, '03-passport');
      await t.enterText(find.byType(TextField).last, 'CI Tester');
      await wait(t, 600);
      await shot(t, '04-passport-named');
      await tapText(t, 'Start saving');

      await waitFor(
        t,
        find.text('Start your map'),
        seconds: 40,
        what: 'Home with no saves',
      );
      await wait(t, 2500); // map tiles
      await shot(t, '05-home-empty');

      // the empty map's card: paste a link, share one in, or bring in old saves
      await tapText(t, 'Paste');
      await waitFor(t, find.text('Paste a link here'));
      await t.enterText(find.byType(TextField).first, mapsLink);
      await wait(t, 500);
      await shot(t, '06-paste-link');
      await tapText(t, 'Find the places');

      await waitFor(
        t,
        find.text('See on map'),
        seconds: 90,
        what: 'the saved place',
      );
      await wait(t, 1200);
      await shot(t, '07-link-saved');
      expect(find.textContaining('Eiffel'), findsWidgets);
      await tapText(t, 'See on map');

      await waitFor(
        t,
        find.textContaining('Eiffel'),
        seconds: 20,
        what: 'the place on Home',
      );
      await wait(t, 3000); // map tiles at the new spot
      await shot(t, '08-home-with-place');

      // the place's own sheet: why it was saved, Directions first, and a quiet Like that fills in
      final row = find.textContaining('Eiffel').last;
      await t.ensureVisible(row);
      await wait(t, 300);
      await t.tap(row);
      await waitFor(t, find.text('Directions'), what: 'the place sheet');
      await wait(t, 1500);
      await shot(t, '08b-place');
      await tapText(t, 'Like');
      await waitFor(t, find.text('Liked'), what: 'the like to land');
      await wait(t, 800);
      await t.binding
          .handlePopRoute(); // the system back gesture closes the sheet
      await wait(t, 1200);

      await tapText(t, 'Lists');
      await tapText(t, 'New list');
      await waitFor(t, find.text('Create'));
      await t.enterText(find.byType(TextField).last, 'Paris weekend');
      await wait(t, 400);
      await shot(t, '09-new-list');
      await tapText(t, 'Create');
      // the CI emulators draw in software and can be very slow here, so allow a minute
      await waitFor(
        t,
        find.text('Paris weekend'),
        seconds: 60,
        what: 'the new list',
      );
      await wait(t, 1200);
      await shot(t, '10-list');
      await t.binding.handlePopRoute(); // the system back gesture
      await wait(t, 1200);

      await t.tap(find.byKey(const ValueKey('open-settings')));
      await waitFor(t, find.text('You'), what: 'Settings');
      await wait(t, 800);
      await shot(t, '11-settings');
      await t.scrollUntilVisible(
        find.text('Delete account'),
        300,
        scrollable: find.byType(Scrollable).first,
        duration: const Duration(milliseconds: 100),
      );
      await wait(t, 600);
      await shot(t, '12-settings-bottom');
      await tapText(t, 'Delete account');
      await waitFor(t, find.text('Delete your account?'));
      await shot(t, '13-delete-confirm');
      await tapText(t, 'Delete');

      await waitFor(
        t,
        find.text('Get started'),
        seconds: 30,
        what: 'the welcome page after deleting',
      );
      await wait(t, 1000);
      await shot(t, '14-after-delete');
    },
  );
}

class _NoLocation extends GeolocatorPlatform {
  @override
  Future<LocationPermission> checkPermission() async =>
      LocationPermission.denied;
  @override
  Future<LocationPermission> requestPermission() async =>
      LocationPermission.denied;
  @override
  Future<bool> isLocationServiceEnabled() async => false;
}
