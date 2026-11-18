import Flutter
import Foundation
import UIKit
import UniformTypeIdentifiers
import WidgetKit

/// App Group に保存されたデータと Flutter をつなぐ単一の入口。
/// native からのイベントは再取得通知だけに使い、実データは MethodChannel の
/// getPending* で一度だけ取得する。
final class IOSIntegrationBridge {
  static let shared = IOSIntegrationBridge()

  /// いま前面にあるウィンドウのチャンネル(iPadでは複数ウィンドウある)。
  private weak var channel: FlutterMethodChannel?
  private lazy var storeResult: Result<PrintNoteSharedStore, Error> = Result {
    try PrintNoteSharedStore()
  }

  private init() {}

  /// ウィンドウ(Flutterエンジン)ごとのチャンネルを作る。最初のものを既定にする。
  func makeChannel(messenger: FlutterBinaryMessenger) -> FlutterMethodChannel {
    let channel = FlutterMethodChannel(
      name: PrintNoteIntegration.methodChannelName,
      binaryMessenger: messenger
    )
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call: call, result: result)
    }
    if self.channel == nil { self.channel = channel }
    return channel
  }

  /// 前面になったウィンドウへ、ウィジェット・共有シートからの知らせを送る。
  func setActive(_ channel: FlutterMethodChannel?) {
    guard let channel else { return }
    self.channel = channel
  }

  /// Share Extension がアプリを起動しないケースでも、次に前面へ
  /// 戻ったときに Flutter が App Group を再取得できるよう通知する。
  func notifyPending() {
    channel?.invokeMethod("sharedItemsAvailable", arguments: nil)
    channel?.invokeMethod("quickAction", arguments: nil)
  }

  @discardableResult
  func handle(url: URL) -> Bool {
    if url.isFileURL { return importFile(url) }
    guard url.scheme?.lowercased() == PrintNoteIntegration.urlScheme else {
      return false
    }

    switch url.host?.lowercased() {
    case "shared-items":
      channel?.invokeMethod("sharedItemsAvailable", arguments: nil)
      return true
    case "quick-action":
      guard
        let rawAction = url.pathComponents.dropFirst().first,
        let action = PrintNoteQuickAction(rawValue: rawAction)
      else { return false }
      return activate(action)
    default:
      return false
    }
  }

  @discardableResult
  func handle(shortcutItem: UIApplicationShortcutItem) -> Bool {
    let actionName = shortcutItem.type
      .split(separator: ".")
      .last
      .map(String.init)
    guard
      let actionName,
      let action = PrintNoteQuickAction(rawValue: actionName)
    else { return false }
    return activate(action)
  }

  /// ほかのアプリの共有シートで「プリントノート」を選んだとき(PDF・画像を開く)。
  /// 共有シートの拡張と同じ受け箱(App Group)に置き、Flutter に知らせる。
  /// Flutter はこれを新しいノートにして開く。起動直後で Flutter がまだ聞いていなくても、
  /// 受け箱に残るので、一覧の画面ができたときに取り込まれる。
  private func importFile(_ url: URL) -> Bool {
    let type = UTType(filenameExtension: url.pathExtension.lowercased())
    let kind: PrintNoteSharedItemType
    if let type, type.conforms(to: .pdf) {
      kind = .pdf
    } else if let type, type.conforms(to: .image) {
      kind = .image
    } else {
      return false
    }
    do {
      _ = try store().stageFile(
        at: url,
        batchId: UUID().uuidString,
        inputIndex: 0,
        type: kind,
        name: url.lastPathComponent,
        mimeType: type?.preferredMIMEType
      )
    } catch {
      NSLog("PrintNote: opened file could not be staged: \(error.localizedDescription)")
      return false
    }
    // iOS が Documents/Inbox に置いた写しは、受け箱に移したので消す。
    if url.path.contains("/Inbox/") { try? FileManager.default.removeItem(at: url) }
    channel?.invokeMethod("sharedItemsAvailable", arguments: nil)
    return true
  }

  private func activate(_ action: PrintNoteQuickAction) -> Bool {
    do {
      try store().setPendingQuickAction(action)
      // Flutter は引数を直接実行せず、pending を再取得して consume する。
      channel?.invokeMethod("quickAction", arguments: nil)
      return true
    } catch {
      return false
    }
  }

  private func handle(call: FlutterMethodCall, result: @escaping FlutterResult) {
    do {
      switch call.method {
      case "getPendingSharedItems":
        result(try store().pendingItems().map(\.flutterDictionary))

      case "completeSharedItems":
        guard
          let arguments = call.arguments as? [String: Any],
          let ids = arguments["ids"] as? [String]
        else {
          result(flutterError(
            code: "invalid_arguments",
            message: "完了する共有データの指定が正しくありません。"
          ))
          return
        }
        try store().complete(ids: ids)
        result(nil)

      case "getPendingQuickAction":
        result(try store().takePendingQuickAction()?.rawValue)

      case "updateWidgetSnapshot":
        guard let arguments = call.arguments as? [String: Any] else {
          result(flutterError(
            code: "invalid_arguments",
            message: "Widget の更新データが正しくありません。"
          ))
          return
        }
        try store().updateWidgetSnapshot(arguments: arguments)
        if #available(iOS 14.0, *) {
          WidgetCenter.shared.reloadAllTimelines()
        }
        result(nil)

      default:
        result(FlutterMethodNotImplemented)
      }
    } catch {
      let code = error is PrintNoteSharedStoreError
        ? "shared_store_unavailable"
        : "ios_integration_failed"
      result(flutterError(
        code: code,
        message: error.localizedDescription,
        details: String(describing: error)
      ))
    }
  }

  private func store() throws -> PrintNoteSharedStore {
    try storeResult.get()
  }

  private func flutterError(
    code: String,
    message: String,
    details: Any? = nil
  ) -> FlutterError {
    FlutterError(code: code, message: message, details: details)
  }
}
