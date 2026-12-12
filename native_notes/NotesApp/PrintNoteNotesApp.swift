import SwiftUI

/// ノート試作のアプリ。外枠だけ SwiftUI で、中身は UIKit（UINavigationController）。
@main
@MainActor
struct PrintNoteNotesApp: App {
    @Environment(\.scenePhase) private var scenePhase
    private let store: DocumentStore
    private let cards: CardLibrary

    init() {
        do {
            let directory = try Self.storeDirectory()
            store = try DocumentStore(directory: directory)
            cards = CardLibrary(folder: try Self.cardsDirectory(notes: directory))
        } catch {
            fatalError("ノートの保存先を作れません: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            NotesRootView(store: store, cards: cards)
        }
        .onChange(of: scenePhase) { _, phase in
            // 裏へ回る前に、予定されている保存を書き切る。
            if phase == .background {
                store.flushAndWait()
                cards.saveNow()
            }
        }
    }

    /// 通常は Documents/notes。UI テストでは空の一時フォルダを使う（DEBUG のみ）。
    private static func storeDirectory() throws -> URL {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-UITestTempStore") {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("uitest-\(UUID().uuidString)", isDirectory: true)
        }
        #endif
        return try DocumentStore.defaultDirectory()
    }

    /// 単語帳は Documents/cards。UI テストの一時フォルダのときは、その中の cards。
    private static func cardsDirectory(notes: URL) throws -> URL {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-UITestTempStore") {
            return notes.appendingPathComponent("cards", isDirectory: true)
        }
        #endif
        return try CardLibrary.defaultFolder()
    }
}

/// UIKit の一覧画面を SwiftUI に載せる。
struct NotesRootView: UIViewControllerRepresentable {
    let store: DocumentStore
    let cards: CardLibrary

    func makeUIViewController(context: Context) -> UINavigationController {
        UINavigationController(rootViewController: NotesListViewController(store: store, cards: cards))
    }

    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}
}
