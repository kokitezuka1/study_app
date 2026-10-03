import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  private let iosIntegrationBridge = IOSIntegrationBridge.shared

  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)

    for context in connectionOptions.urlContexts {
      _ = iosIntegrationBridge.handle(url: context.url)
    }
    if let shortcutItem = connectionOptions.shortcutItem {
      _ = iosIntegrationBridge.handle(shortcutItem: shortcutItem)
    }
  }

  override func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    let unhandled = Set(contexts.filter { context in
      !iosIntegrationBridge.handle(url: context.url)
    })
    if !unhandled.isEmpty {
      super.scene(scene, openURLContexts: unhandled)
    }
  }

  override func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
    if let url = userActivity.webpageURL, iosIntegrationBridge.handle(url: url) {
      return
    }
    super.scene(scene, continue: userActivity)
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    iosIntegrationBridge.notifyPending()
  }

  override func windowScene(
    _ windowScene: UIWindowScene,
    performActionFor shortcutItem: UIApplicationShortcutItem,
    completionHandler: @escaping (Bool) -> Void
  ) {
    if iosIntegrationBridge.handle(shortcutItem: shortcutItem) {
      completionHandler(true)
      return
    }
    super.windowScene(
      windowScene,
      performActionFor: shortcutItem,
      completionHandler: completionHandler
    )
  }
}
