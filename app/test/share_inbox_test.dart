import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:spotlist/share_inbox.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('spotlist/share_inbox');
  late bool pending;
  late int changeCount;
  late Object? clip;
  late List<String> calls;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    pending = false;
    changeCount = 1;
    clip = null;
    calls = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          if (call.method == 'status')
            return {'pending': pending, 'changeCount': changeCount};
          if (call.method == 'take') return clip;
          return null;
        });
  });
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('nothing waiting when the clipboard has no Spotlist hand-off', () async {
    expect(await ShareInbox.hasNew(), isFalse);
  });

  test(
    'a new hand-off is offered once, and checking never reads the clipboard',
    () async {
      pending = true;
      changeCount = 7;
      clip = 'https://www.instagram.com/reel/Abc1/';
      expect(await ShareInbox.hasNew(), isTrue);
      expect(calls, isNot(contains('take')));
      expect(await ShareInbox.take(), (
        'https://www.instagram.com/reel/Abc1/',
        null,
      ));
      expect(await ShareInbox.hasNew(), isFalse); // already handled
    },
  );

  test('a link that arrived the normal way is not offered again', () async {
    pending = true;
    changeCount = 9;
    await ShareInbox.markHandled();
    expect(await ShareInbox.hasNew(), isFalse);
    changeCount = 10; // a later share
    expect(await ShareInbox.hasNew(), isTrue);
  });

  test('refused paste gives null and is not offered again', () async {
    pending = true;
    changeCount = 3;
    clip = null;
    expect(await ShareInbox.take(), (null, null));
    expect(await ShareInbox.hasNew(), isFalse);
  });

  test('the share sheet\'s key comes with the link', () async {
    pending = true;
    changeCount = 4;
    clip = {'text': ' https://www.instagram.com/reel/Abc2/ ', 'key': 'k' * 64};
    expect(await ShareInbox.take(), (
      'https://www.instagram.com/reel/Abc2/',
      'k' * 64,
    ));
  });

  test('Android never asks', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    pending = true;
    expect(await ShareInbox.hasNew(), isFalse);
    expect(calls, isEmpty);
  });
}
