import Flutter
import UIKit

/// iPadの複数ウィンドウ。ウィンドウごとにFlutterの画面(とエンジン)を作る。
class SceneDelegate: FlutterSceneDelegate {
  private let iosIntegrationBridge = IOSIntegrationBridge.shared

  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    if let windowScene = scene as? UIWindowScene {
      let document = connectionOptions.userActivities
        .compactMap { WindowHub.documentId(in: $0) }
        .first ?? WindowHub.documentId(in: session.stateRestorationActivity)
      let controller = WindowHub.shared.controller(for: session, document: document)
      let window = UIWindow(windowScene: windowScene)
      window.rootViewController = controller
      self.window = window
      window.makeKeyAndVisible()
    }
    super.scene(scene, willConnectTo: session, options: connectionOptions)

    // 共有シートやウィジェットから新しいウィンドウで開かれたときは、そのウィンドウへ知らせる
    // (前に使っていた別のウィンドウ=裏に回したホストで取り込んで開かないように)。
    activateIntegration()
    for context in connectionOptions.urlContexts {
      _ = iosIntegrationBridge.handle(url: context.url)
    }
    if let shortcutItem = connectionOptions.shortcutItem {
      _ = iosIntegrationBridge.handle(shortcutItem: shortcutItem)
    }
  }

  override func sceneDidDisconnect(_ scene: UIScene) {
    if let controller = window?.rootViewController as? FlutterViewController {
      WindowHub.shared.windowClosed(controller)
    }
    super.sceneDidDisconnect(scene)
  }

  override func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    activateIntegration()
    let unhandled = Set(contexts.filter { context in
      !iosIntegrationBridge.handle(url: context.url)
    })
    if !unhandled.isEmpty {
      super.scene(scene, openURLContexts: unhandled)
    }
  }

  override func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
    if let id = WindowHub.documentId(in: userActivity),
      let controller = window?.rootViewController as? FlutterViewController
    {
      WindowHub.shared.open(document: id, in: controller)
      return
    }
    if let url = userActivity.webpageURL, iosIntegrationBridge.handle(url: url) {
      return
    }
    super.scene(scene, continue: userActivity)
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    activateIntegration()
    iosIntegrationBridge.notifyPending()
  }

  override func windowScene(
    _ windowScene: UIWindowScene,
    performActionFor shortcutItem: UIApplicationShortcutItem,
    completionHandler: @escaping (Bool) -> Void
  ) {
    activateIntegration()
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

  /// ウィジェットや共有シートからの知らせは、いま使っているウィンドウへ送る。
  private func activateIntegration() {
    guard let controller = window?.rootViewController as? FlutterViewController else { return }
    iosIntegrationBridge.setActive(WindowHub.shared.integrationChannel(of: controller))
  }
}

/// Flutterのエンジン1つぶんの、ネイティブ側の部品。
struct EngineParts {
  let channels: [FlutterMethodChannel]
  let ink: InkChannelBridge
  let speech: SpeechTranscriptionBridge
  let pdf: PdfPageRenderer
  let pencil: PencilInteractionBridge
  let integration: FlutterMethodChannel
  /// ほかのアプリからドラッグした画像を受け取る(AppDelegate.swift の ImageDropBridge)。
  let drop: ImageDropBridge
}

/// 開いているウィンドウ(Flutterの画面)をまとめ、ウィンドウ間の連絡を中継する。
///
/// - 最初に作ったウィンドウが「ホスト」。保存データ(Hive)を開くのはホストだけで、
///   ほかのウィンドウはホストに読み書きを頼む(lib/data/app_boxes.dart)。
/// - ホストのウィンドウを閉じても、その画面は手放さずに裏で動かし続け、
///   次に開くウィンドウでそのまま使う。データの持ち主がいなくならないように。
final class WindowHub {
  static let shared = WindowHub()
  static let activityType = "com.printnote.window"
  private static let documentKey = "document"

  private final class Entry {
    let id: Int
    weak var controller: FlutterViewController?
    let channel: FlutterMethodChannel
    let parts: EngineParts?
    let interaction = UIPencilInteraction()
    var document: String?

    init(id: Int, controller: FlutterViewController, channel: FlutterMethodChannel,
         parts: EngineParts?, document: String?) {
      self.id = id
      self.controller = controller
      self.channel = channel
      self.parts = parts
      self.document = document
    }
  }

  private var entries: [Int: Entry] = [:]
  private var nextId = 1
  private var hostId: Int?
  /// 閉じたホストのウィンドウの画面(裏で動かし続ける)。
  private var parkedHost: FlutterViewController?
  private var pendingParts: EngineParts?

  private init() {}

  static func documentId(in activity: NSUserActivity?) -> String? {
    guard let activity, activity.activityType == activityType else { return nil }
    return activity.userInfo?[documentKey] as? String
  }

  func engineInitialized(_ parts: EngineParts) {
    pendingParts = parts
  }

  /// 新しいウィンドウに置くFlutterの画面。閉じたホストがあれば、それを使う。
  func controller(for session: UISceneSession, document: String?) -> FlutterViewController {
    if let parked = parkedHost {
      parkedHost = nil
      if let document { open(document: document, in: parked) }
      notifyWindowCount()
      return parked
    }
    pendingParts = nil
    let controller = WindowFlutterViewController(project: nil, nibName: nil, bundle: nil)
    let parts = pendingParts
    pendingParts = nil
    let id = nextId
    nextId += 1
    let channel = FlutterMethodChannel(
      name: "study_app/windows", binaryMessenger: controller.binaryMessenger)
    let entry = Entry(
      id: id, controller: controller, channel: channel, parts: parts, document: document)
    entries[id] = entry
    if hostId == nil { hostId = id }
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, from: id, result: result)
    }
    if let parts {
      parts.ink.hostController = controller
      entry.interaction.delegate = parts.pencil
      controller.view.addInteraction(entry.interaction)
      parts.drop.view = controller.view
      controller.view.addInteraction(UIDropInteraction(delegate: parts.drop))
    }
    notifyWindowCount()
    return controller
  }

  func windowClosed(_ controller: FlutterViewController) {
    guard let entry = entry(of: controller) else { return }
    if entry.id == hostId {
      parkedHost = controller
      // 裏に回ったホストは、開いていたノートを閉じて一覧に戻る。
      entry.channel.invokeMethod("parked", arguments: nil)
    } else {
      entries[entry.id] = nil
    }
    notifyWindowCount()
  }

  /// ウィンドウを閉じてもエンジンを止めない画面(ホスト)。
  func keepsAlive(_ controller: FlutterViewController) -> Bool {
    guard let hostId else { return false }
    return entries[hostId]?.controller === controller
  }

  func integrationChannel(of controller: FlutterViewController) -> FlutterMethodChannel? {
    entry(of: controller)?.parts?.integration
  }

  func open(document: String, in controller: FlutterViewController) {
    entry(of: controller)?.channel.invokeMethod("openDocument", arguments: document)
  }

  private func entry(of controller: FlutterViewController) -> Entry? {
    entries.values.first { $0.controller === controller }
  }

  private func prune() {
    for (id, entry) in entries where entry.controller == nil {
      entries[id] = nil
    }
  }

  private func notifyWindowCount() {
    prune()
    let count = entries.count
    for entry in entries.values {
      entry.channel.invokeMethod("windows", arguments: count - 1)
    }
  }

  private func handle(_ call: FlutterMethodCall, from id: Int, result: @escaping FlutterResult) {
    switch call.method {
    case "info":
      prune()
      result([
        "supported": UIDevice.current.userInterfaceIdiom == .pad
          && UIApplication.shared.supportsMultipleScenes,
        "host": id == hostId,
        "id": id,
        "others": entries.count - 1,
        "document": entries[id]?.document as Any,
      ])
      entries[id]?.document = nil

    case "toHost":
      guard let hostId, hostId != id, let host = entries[hostId], host.controller != nil else {
        result(FlutterError(code: "no_host", message: "保存データを持つウィンドウがありません", details: nil))
        return
      }
      host.channel.invokeMethod(
        "request", arguments: ["from": id, "payload": call.arguments as Any]
      ) { reply in
        result(reply)
      }

    case "broadcast":
      prune()
      for entry in entries.values where entry.id != id {
        entry.channel.invokeMethod("changed", arguments: call.arguments)
      }
      result(nil)

    case "open":
      let args = call.arguments as? [String: Any]
      let activity = NSUserActivity(activityType: Self.activityType)
      if let document = args?["document"] as? String {
        activity.userInfo = [Self.documentKey: document]
        activity.title = "ノート"
      }
      let options = UIScene.ActivationRequestOptions()
      options.requestingScene = entries[id]?.controller?.view.window?.windowScene
      UIApplication.shared.requestSceneSessionActivation(
        nil, userActivity: activity, options: options
      ) { error in
        NSLog("PrintNote: new window failed: \(error.localizedDescription)")
      }
      result(nil)

    default:
      result(FlutterMethodNotImplemented)
    }
  }
}

/// ウィンドウ用のFlutterの画面。
///
/// Flutterは、ウィンドウ(UIScene)が閉じるとその画面のエンジンを止める
/// (FlutterViewController の sceneWillDisconnect:)。保存データを持つホストの
/// エンジンが止まるとほかのウィンドウが保存できなくなるので、ホストだけは止めない。
final class WindowFlutterViewController: FlutterViewController {
  private static let disconnectSelector = Selector(("sceneWillDisconnect:"))

  @objc(sceneWillDisconnect:)
  func printNoteSceneWillDisconnect(_ notification: Notification) {
    if WindowHub.shared.keepsAlive(self) { return }
    guard
      let method = class_getInstanceMethod(FlutterViewController.self, Self.disconnectSelector)
    else { return }
    typealias Original = @convention(c) (AnyObject, Selector, Notification) -> Void
    let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
    original(self, Self.disconnectSelector, notification)
  }
}
