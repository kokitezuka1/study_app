import SwiftUI

/// ノート試作のアプリ。外枠だけ SwiftUI で、中身は UIKit（UINavigationController）。
@main
@MainActor
struct PrintNoteNotesApp: App {
    @Environment(\.scenePhase) private var scenePhase
    private let store: DocumentStore

    init() {
        do {
            store = try DocumentStore(directory: Self.storeDirectory())
        } catch {
            fatalError("ノートの保存先を作れません: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            NotesRootView(store: store)
        }
        .onChange(of: scenePhase) { _, phase in
            // 裏へ回る前に、予定されている保存を書き切る。
            if phase == .background {
                store.flushAndWait()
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
}

/// UIKit の一覧画面を SwiftUI に載せる。
struct NotesRootView: UIViewControllerRepresentable {
    let store: DocumentStore

    func makeUIViewController(context: Context) -> UINavigationController {
        UINavigationController(rootViewController: NotesListViewController(store: store))
    }

    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}
}
