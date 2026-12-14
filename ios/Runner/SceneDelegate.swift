import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions
  ) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    openTransfersIfNeeded(connectionOptions.urlContexts)
  }

  override func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    let otherContexts = Set(contexts.filter { $0.url.scheme != "datadash-open" })
    if !otherContexts.isEmpty { super.scene(scene, openURLContexts: otherContexts) }
    openTransfersIfNeeded(contexts)
  }

  private func openTransfersIfNeeded(_ contexts: Set<UIOpenURLContext>) {
    guard contexts.contains(where: { $0.url.scheme == "datadash-open" && $0.url.host == "transfers" }) else {
      return
    }
    (UIApplication.shared.delegate as? AppDelegate)?.openTransfersFromActivity()
  }
}
