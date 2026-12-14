import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  /// A spotlist:// link that launched the app (from the share extension), sent on once the scene is active.
  private var launchLinks: Set<UIOpenURLContext> = []

  override func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions
  ) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    // On a cold start Flutter gives the launch link to only one plugin, and receive_sharing_intent claims every
    // launch link, so app_links may never see it. Re-send ours as an ordinary "link opened" event, which
    // receive_sharing_intent passes on for schemes it doesn't own. A duplicate is dropped in main.dart.
    launchLinks = connectionOptions.urlContexts.filter { $0.url.scheme == "spotlist" }
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    guard !launchLinks.isEmpty else { return }
    let links = launchLinks
    launchLinks = []
    self.scene(scene, openURLContexts: links)
  }
}
