import 'dart:async';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Spotlist's haptic vocabulary: one place decides how each moment feels, so the whole app speaks one language.
///
/// iPhone: these map to Apple's selection, impact and notification feedback (the Taptic Engine).
/// Android: to the system's own haptic constants (clock tick, keyboard tap, confirm, reject), which follow the
/// phone's "touch feedback" setting. Everything can be switched off in Settings.
class Haptics {
  Haptics._();

  static bool enabled = true;
  static const _key = 'haptics';

  static Future<void> load(SharedPreferences prefs) async {
    enabled = prefs.getBool(_key) ?? true;
  }

  static Future<void> setEnabled(SharedPreferences prefs, bool on) async {
    enabled = on;
    await prefs.setBool(_key, on);
    if (on) success(); // a taste of what was just turned on
  }

  static DateTime _lastTick = DateTime(0);

  // ------------------------------------------------------------ single beats
  /// The lightest detent: tabs, chips, toggles, a sheet snapping to its next height.
  static void select() {
    if (enabled) HapticFeedback.selectionClick();
  }

  /// [select], at most once every 60 ms: for things that can fire in a burst (scrubbing, steps arriving).
  static void tick() {
    final now = DateTime.now();
    if (now.difference(_lastTick).inMilliseconds < 60) return;
    _lastTick = now;
    select();
  }

  /// A button press: a small, solid tap.
  static void tap() {
    if (enabled) HapticFeedback.lightImpact();
  }

  /// Something opens or lands: a pin chosen, a sheet rising, a card placed.
  static void pop() {
    if (enabled) HapticFeedback.mediumImpact();
  }

  /// A weighty moment: a long press, a removal going through.
  static void thud() {
    if (enabled) HapticFeedback.heavyImpact();
  }

  static void success() {
    if (enabled) HapticFeedback.successNotification();
  }

  static void warning() {
    if (enabled) HapticFeedback.warningNotification();
  }

  static void error() {
    if (enabled) HapticFeedback.errorNotification();
  }

  // ------------------------------------------------------------ patterns
  static Future<void> _pattern(List<(int, void Function())> beats) async {
    if (!enabled) return;
    for (final (delay, beat) in beats) {
      if (delay > 0) await Future.delayed(Duration(milliseconds: delay));
      beat();
    }
  }

  /// A heartbeat, for a like: lub-dub.
  static Future<void> heartbeat() => _pattern([
    (0, HapticFeedback.mediumImpact),
    (120, HapticFeedback.lightImpact),
  ]);

  /// Places pinned: a quick drum roll that resolves into success, timed with the confetti burst.
  static Future<void> celebrate() => _pattern([
    (0, HapticFeedback.mediumImpact),
    (70, HapticFeedback.lightImpact),
    (60, HapticFeedback.lightImpact),
    (90, HapticFeedback.successNotification),
  ]);

  /// Pins landing on the map one after another: a soft tick per pin, in step with their staggered drop.
  static Future<void> drops(int count) {
    final n = count.clamp(0, 6);
    return _pattern([
      for (var i = 0; i < n; i++)
        (i == 0 ? 160 : 40, HapticFeedback.selectionClick),
    ]);
  }

  /// A gentle double knock: something nearby wants your attention.
  static Future<void> knock() => _pattern([
    (0, HapticFeedback.lightImpact),
    (140, HapticFeedback.lightImpact),
  ]);
}
