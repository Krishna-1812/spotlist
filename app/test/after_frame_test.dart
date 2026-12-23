import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spotlist/ui.dart';

void main() {
  testWidgets('an idle app draws a frame by itself, so a shared link opens', (
    t,
  ) async {
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
    expect(t.binding.hasScheduledFrame, isFalse);
    var opened = false;
    afterFrame(() => opened = true);
    expect(t.binding.hasScheduledFrame, isTrue);
    await t.pump();
    expect(opened, isTrue);
  });
}
