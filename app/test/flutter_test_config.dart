import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Tests measure text with the app's real fonts, not the test font's square letters.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final (family, prefix) in [
    ('Jakarta', 'PlusJakartaSans'),
    ('Bricolage', 'BricolageGrotesque'),
  ]) {
    final loader = FontLoader(family);
    for (final f in Directory(
      'assets/google_fonts',
    ).listSync().whereType<File>()) {
      if (!f.path.split('/').last.startsWith(prefix)) continue;
      loader.addFont(Future.value(ByteData.sublistView(f.readAsBytesSync())));
    }
    await loader.load();
  }
  await testMain();
}
