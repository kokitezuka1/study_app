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
        AppServices.start(store: store, cards: cards)
    }

    var body: some Scene {
        WindowGroup {
            NotesRootView(store: store, cards: cards)
                .onOpenURL { url in
                    if ExternalURLHandler.shared.handle(url) { return }
                    _ = SharedImportCoordinator.shared.handleOpenURL(url)
                }
        }
        // メニューバー（Mac・iPad のキーボード）: 新規ノート・すべてを検索・設定（Platform/AppMenuCommands.swift）。
        .commands { NotesMenuCommands() }
        .onChange(of: scenePhase) { _, phase in
            // 裏へ回る前に、予定されている保存を書き切る。
            if phase == .background {
                store.flushAndWait()
                cards.saveNow()
                AppServices.shared?.didEnterBackground()
            } else if phase == .active {
                AppServices.shared?.willEnterForeground()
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

    func makeUIViewController(context: Context) -> LibrarySplitViewController {
        let store = store
        let split = LibrarySplitViewController(store: store, cards: cards)
        AppMenuRouter.shared.register(split)
        // ショートカット・URL から「このノートを開いて」が来たら開く（printnote://open）。
        ExternalOpenRouter.shared.handler = ExternalOpenRouter.libraryHandler(store: store, split: split)
        // 共有シートや「このアプリで開く」で届いたものは、取り込んだノートを開く。
        SharedImportCoordinator.shared.configure(store: store) { [weak split] result in
            guard let split else { return }
            let nav = split.currentNavigation
            SharedImportCoordinator.presentResult(result, from: nav) { doc in
                nav.pushViewController(NoteEditorViewController(store: store, document: doc), animated: true)
            }
        }
        return split
    }

    func updateUIViewController(_ uiViewController: LibrarySplitViewController, context: Context) {}
}
