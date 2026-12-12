import Foundation

/// 起動のしかたで変わる設定。
struct AppEnvironment: Sendable {
  /// UI テストで起動された(`-uiTesting`)。保存先を分け、起動のたびに空にする。
  var isUITesting: Bool
  /// 指でも書ける(`-fingerDrawing`)。シミュレーターと UI テスト用。
  /// このときスクロールは2本指になる。ふだん(iPad 実機)は Pencil だけで書く。
  var fingerDrawing: Bool
  var notesDirectory: URL

  static let current: AppEnvironment = {
    let args = ProcessInfo.processInfo.arguments
    let uiTesting = args.contains("-uiTesting")
    let dir = NoteStore.defaultDirectoryURL(folderName: uiTesting ? "notes-uitest" : "notes")
    if uiTesting {
      try? FileManager.default.removeItem(at: dir)
    }
    return AppEnvironment(
      isUITesting: uiTesting,
      fingerDrawing: uiTesting || args.contains("-fingerDrawing"),
      notesDirectory: dir)
  }()
}
