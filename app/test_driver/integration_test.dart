// Saves the screenshots the device test takes into $SCREENSHOT_DIR (default: build/screens).
import 'dart:io';

import 'package:integration_test/integration_test_driver_extended.dart';

Future<void> main() async {
  final dir = Platform.environment['SCREENSHOT_DIR'] ?? 'build/screens';
  await integrationDriver(
    onScreenshot: (name, bytes, [args]) async {
      final f = File('$dir/$name.png');
      await f.parent.create(recursive: true);
      await f.writeAsBytes(bytes);
      return true;
    },
  );
}
