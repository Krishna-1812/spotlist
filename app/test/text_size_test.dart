import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spotlist/theme.dart';

void main() {
  test('small words grow all the way, headings less, and order is kept', () {
    final s = ReaderScaler.of(const TextScaler.linear(2));
    expect(s.scale(14), 28);
    expect(s.scale(16), 32);
    expect(s.scale(38), closeTo(38 * 1.33, 0.1));
    var last = 0.0;
    for (double f = 8; f < 60; f += 0.5) {
      expect(
        s.scale(f),
        greaterThan(last),
      ); // a heading never ends up smaller than the text under it
      last = s.scale(f);
    }
  });

  test(
    'normal and smaller sizes are left alone, and huge ones stop at double',
    () {
      expect(ReaderScaler.of(TextScaler.noScaling).scale(20), 20);
      expect(
        ReaderScaler.of(const TextScaler.linear(0.9)).scale(20),
        closeTo(18, 0.01),
      );
      expect(ReaderScaler.of(const TextScaler.linear(3.1)).scale(14), 28);
      expect(
        ReaderScaler.of(
          const TextScaler.linear(2),
        ).clamp(maxScaleFactor: 1.3).scale(10),
        13,
      );
    },
  );
}
