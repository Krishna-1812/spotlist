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
/// which doesn't make iOS show a paste prompt; `take` reads the link, and is called only when the user asks.
enum ShareInbox {
  static let pasteboardType = "app.spotlist.share"

  static func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "spotlist/share_inbox", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      let pb = UIPasteboard.general
      switch call.method {
      case "status":
        result(["pending": pb.contains(pasteboardTypes: [pasteboardType]), "changeCount": pb.changeCount])
      case "take":
        if let data = pb.data(forPasteboardType: pasteboardType), let text = String(data: data, encoding: .utf8) {
          result(text)
        } else {
          result(nil)
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
