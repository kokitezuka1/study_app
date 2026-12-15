import SwiftUI
import UIKit

/// メニューバーから頼めること（Mac のメニューバー・iPad のキーボードの ⌘ 長押しの一覧）。
enum AppMenuCommand: Sendable {
    case newNote
    case search
    case settings
    case todayReview
}

/// メニューバーの「ファイル › 新規ノート」「ノート › すべてを検索」「ノート › 今日の復習を始める（⌘R）」「設定…」。
/// SwiftUI の .commands から、いちばん前の窓の本棚（LibrarySplitViewController）へ渡す。
struct NotesMenuCommands: Commands {
    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("新規ノート") { AppMenuRouter.send(.newNote) }
                .keyboardShortcut("n", modifiers: .command)
        }
        CommandGroup(replacing: .appSettings) {
            Button("設定…") { AppMenuRouter.send(.settings) }
                .keyboardShortcut(",", modifiers: .command)
        }
        CommandMenu("ノート") {
            // ⌘F はノートの中の検索（編集画面）。アプリ全体は ⇧⌘F。
            Button("すべてを検索") { AppMenuRouter.send(.search) }
                .keyboardShortcut("f", modifiers: [.command, .shift])
            // ホームの「今日の復習を始める」と同じ（Cards/TodayReviewStart.swift）。
            Button("今日の復習を始める") { AppMenuRouter.send(.todayReview) }
                .keyboardShortcut("r", modifiers: .command)
        }
    }
}

/// 窓ごとの本棚を覚えておき、メニューの命令をいちばん前の窓へ渡す。
@MainActor
final class AppMenuRouter {
    static let shared = AppMenuRouter()

    private let splits = NSHashTable<LibrarySplitViewController>.weakObjects()

    func register(_ split: LibrarySplitViewController) {
        splits.add(split)
    }

    /// メニューの命令はメインスレッドで届く。
    nonisolated static func send(_ command: AppMenuCommand) {
        MainActor.assumeIsolated {
            AppMenuRouter.shared.perform(command)
        }
    }

    func perform(_ command: AppMenuCommand) {
        let all = splits.allObjects
        guard let split = NotesWindowRouter.shared.activeSplit()
            ?? all.first(where: { $0.view.window?.isKeyWindow == true }) ?? all.last else { return }
        switch command {
        case .newNote: split.createNoteFromMenu()
        case .search: split.presentGlobalSearchFromMenu()
        case .settings: split.presentSettingsFromMenu()
        case .todayReview: split.startTodayReview(dismissingSheets: false)
        }
    }
}
