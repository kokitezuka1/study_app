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

@available(iOS 16.0, *)
struct AddStudyTimeIntent: AppIntent {
  static var title: LocalizedStringResource = "勉強時間を記録"
  static var description = IntentDescription("勉強時間を記録する画面を開きます。")
  static var openAppWhenRun = true

  func perform() async throws -> some IntentResult {
    try PrintNoteSharedStore().setPendingQuickAction(.addStudy)
    return .result()
  }
}

@available(iOS 16.0, *)
struct PlayMorningAudioIntent: AppIntent {
  static var title: LocalizedStringResource = "今朝の音声を聞く"
  static var description = IntentDescription("今朝の学校連絡の音声を再生します。")
  static var openAppWhenRun = true

  func perform() async throws -> some IntentResult {
    try PrintNoteSharedStore().setPendingQuickAction(.morningAudio)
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
    AppShortcut(
      intent: AddStudyTimeIntent(),
      phrases: [
        "\(.applicationName)で勉強時間を記録",
        "\(.applicationName)に勉強時間をつける",
      ],
      shortTitle: "勉強時間を記録",
      systemImageName: "timer"
    )
    AppShortcut(
      intent: PlayMorningAudioIntent(),
      phrases: [
        "\(.applicationName)で今朝の音声を聞く",
        "\(.applicationName)で学校連絡を聞く",
      ],
      shortTitle: "今朝の音声",
      systemImageName: "headphones"
    )
  }
}
#endif
