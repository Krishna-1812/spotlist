import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "SpotlistShareInbox") {
      ShareInbox.register(messenger: registrar.messenger())
    }
  }
}

/// The share extension's fallback hand-off: a link it left on the clipboard under a private marker
/// (see ShareExtension/ShareViewController.swift). `status` only looks at the clipboard's types and change count,
/// which doesn't make iOS show a paste prompt; `take` reads the link, with the share sheet's key if it left one,
/// and is called only when the user asks. `key` is the key both use to save links (Shared/ShareKey.swift).
enum ShareInbox {
  static let pasteboardType = "app.spotlist.share"
  static let keyPasteboardType = "app.spotlist.share-key"

  static func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "spotlist/share_inbox", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      let pb = UIPasteboard.general
      switch call.method {
      case "key":
        result(ShareKey.readOrMake(seed: call.arguments as? String))
      case "status":
        result(["pending": pb.contains(pasteboardTypes: [pasteboardType]), "changeCount": pb.changeCount])
      case "take":
        // One read of the whole item, so iOS asks to allow pasting once, not once per type.
        guard let item = pb.items.first(where: { $0[pasteboardType] != nil }),
          let text = string(item[pasteboardType])
        else {
          result(nil)
          return
        }
        var out: [String: String] = ["text": text]
        if let key = string(item[keyPasteboardType]) { out["key"] = key }
        result(out)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  private static func string(_ value: Any?) -> String? {
    if let s = value as? String { return s }
    if let d = value as? Data { return String(data: d, encoding: .utf8) }
    return nil
  }
}
