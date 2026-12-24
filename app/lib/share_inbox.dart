import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// iPhone only: what the app and its share extension (ios/ShareExtension/ShareViewController.swift) have between them.
///
/// Normally that's just [key]: the share sheet saves links with it, without opening Spotlist. When it couldn't save
/// (nobody signed in, no network), it leaves the link on the clipboard under a private marker, and when the user next
/// opens Spotlist we offer to save it.
///
/// Checking for the marker doesn't read the clipboard, so iOS shows no paste prompt; only [take] reads it, and only
/// when the user taps Save. The clipboard's change count tells a new hand-off from one already dealt with.
class ShareInbox {
  static const _channel = MethodChannel('spotlist/share_inbox');
  static const _seenKey = 'share_inbox_seen_change';

  static Future<(bool, int)?> _status() async {
    if (defaultTargetPlatform != TargetPlatform.iOS) return null;
    try {
      final m = await _channel.invokeMapMethod<String, dynamic>('status');
      if (m == null) return null;
      return (m['pending'] == true, (m['changeCount'] as num?)?.toInt() ?? -1);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// The key the share sheet saves links with, from the keychain spot it shares with the app (made now if there is
  /// none yet; [seed] is one from before they shared it). Null where there is no such thing: Android, the web.
  static Future<String?> key({String? seed}) async {
    if (defaultTargetPlatform != TargetPlatform.iOS) return null;
    try {
      return await _channel.invokeMethod<String>('key', seed);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  /// A hand-off is waiting that we haven't shown or handled yet.
  static Future<bool> hasNew() async {
    final st = await _status();
    if (st == null || !st.$1) return false;
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(_seenKey) != st.$2;
  }

  /// The share sheet left a link in the last hour. A key that arrives in a link is only believed while this is
  /// true: any web page can make a spotlist:// link, but only the share sheet can leave the marker.
  static Future<bool> leftSomething() async => (await _status())?.$1 ?? false;

  /// The current clipboard contents have been dealt with (the link arrived another way, or the user said no).
  static Future<void> markHandled() async {
    final st = await _status();
    if (st == null) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_seenKey, st.$2);
  }

  /// Reads the shared link (iOS may ask the user to allow pasting), and the share sheet's key if it left one.
  /// The link is null if it's gone or pasting was refused.
  static Future<(String?, String?)> take() async {
    Object? got;
    try {
      got = await _channel.invokeMethod<Object?>('take');
    } on PlatformException {
      got = null;
    }
    await markHandled();
    String? clean(Object? v) =>
        (v is String && v.trim().isNotEmpty) ? v.trim() : null;
    if (got is Map) return (clean(got['text']), clean(got['key']));
    return (clean(got), null);
  }
}
