import AppIntents
import Foundation

@available(iOS 16.0, *)
struct ScanPrintIntent: AppIntent {
  static var title: LocalizedStringResource = "スキャン"
  static var description = IntentDescription("カメラでプリントをスキャンします。")
  static var openAppWhenRun = true

  func perform() async throws -> some IntentResult {
    try PrintNoteSharedStore().setPendingQuickAction(.scan)
    return .result()
  }
}

@available(iOS 16.0, *)
struct CreateBlankNoteIntent: AppIntent {
  static var title: LocalizedStringResource = "白紙ノート"
  static var description = IntentDescription("新しい白紙ノートを作ります。")
  static var openAppWhenRun = true

  func perform() async throws -> some IntentResult {
    try PrintNoteSharedStore().setPendingQuickAction(.blank)
    return .result()
  }
}

@available(iOS 16.0, *)
struct OpenLastNoteIntent: AppIntent {
  static var title: LocalizedStringResource = "最後のノート"
  static var description = IntentDescription("最後に開いたノートを表示します。")
  static var openAppWhenRun = true

  func perform() async throws -> some IntentResult {
    try PrintNoteSharedStore().setPendingQuickAction(.lastNote)
    return .result()
  }
}

#if PRINTNOTE_MAIN_APP
@available(iOS 16.0, *)
struct PrintNoteAppShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: ScanPrintIntent(),
      phrases: [
        "\(.applicationName)でスキャン",
        "\(.applicationName)でプリントを取り込む",
      ],
      shortTitle: "スキャン",
      systemImageName: "doc.viewfinder"
    )
    AppShortcut(
      intent: CreateBlankNoteIntent(),
      phrases: [
        "\(.applicationName)で白紙ノート",
        "\(.applicationName)で新しいノート",
      ],
      shortTitle: "白紙ノート",
      systemImageName: "square.and.pencil"
    )
    AppShortcut(
      intent: OpenLastNoteIntent(),
      phrases: [
        "\(.applicationName)で最後のノート",
        "\(.applicationName)で前のノートを開く",
      ],
      shortTitle: "最後のノート",
      systemImageName: "clock.arrow.circlepath"
    )
  }
}
#endif
