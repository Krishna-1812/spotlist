// Widget tests draw text in a placeholder font unless the real ones are loaded. Tests that care about layout
// (a label that must fit its chip) load the app's own fonts with this first.
import 'package:flutter/services.dart';

const _families = {
  'PlusJakartaSans': [
    'PlusJakartaSans-Regular',
    'PlusJakartaSans-Italic',
    'PlusJakartaSans-Medium',
    'PlusJakartaSans-SemiBold',
    'PlusJakartaSans-Bold',
    'PlusJakartaSans-ExtraBold',
  ],
  'BricolageGrotesque': [
    'BricolageGrotesque-SemiBold',
    'BricolageGrotesque-Bold',
    'BricolageGrotesque-ExtraBold',
  ],
};

Future<void> loadAppFonts() async {
  for (final MapEntry(key: family, value: files) in _families.entries) {
    final loader = FontLoader(family);
    for (final f in files) {
      loader.addFont(rootBundle.load('assets/fonts/$f.ttf'));
    }
    await loader.load();
  }
}
