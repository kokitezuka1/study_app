import SwiftUI

/// ノート試作のアプリ。外枠だけ SwiftUI で、中身は UIKit（UINavigationController）。
@main
@MainActor
struct PrintNoteNotesApp: App {
    @Environment(\.scenePhase) private var scenePhase
    /// ホーム画面のクイックアクションと裏での同期（Platform/AppDelegate.swift）。
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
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
        // ふつうのウインドウ（iPad では Stage Manager・Split View で何枚でも開ける）。
        WindowGroup {
            NotesSceneView(store: store, cards: cards, requestedNoteID: nil)
        }
        // メニューバー（Mac・iPad のキーボード）: 新規ノート・すべてを検索・設定（Platform/AppMenuCommands.swift）。
        .commands { NotesMenuCommands() }
        .onChange(of: scenePhase) { _, phase in handleAppPhase(phase) }

        // 「新しいウインドウで開く」: そのノートを開いた本棚のウインドウ（値はノートの id。復元でも戻る）。
        WindowGroup(id: NoteWindowScene.id, for: String.self) { noteID in
            NotesSceneView(store: store, cards: cards, requestedNoteID: noteID.wrappedValue)
        }
        .onChange(of: scenePhase) { _, phase in handleAppPhase(phase) }
    }

    /// アプリ全体の前後（すべてのウインドウが裏へ回った・どれかが前に来た）。2つのウインドウの組から同じ知らせが来ても1回だけ。
    private func handleAppPhase(_ phase: ScenePhase) {
        guard AppPhaseGate.enter(phase) else { return }
        // 裏へ回る前に、予定されている保存を書き切る。
        if phase == .background {
            store.flushAndWait()
            cards.saveNow()
            AppServices.shared?.didEnterBackground()
        } else if phase == .active {
            AppServices.shared?.willEnterForeground()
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

/// 同じアプリ全体の知らせを2回扱わない（ウインドウの組ごとに onChange があるため）。
@MainActor
enum AppPhaseGate {
    private static var last: ScenePhase?

    static func enter(_ phase: ScenePhase) -> Bool {
        guard last != phase else { return false }
        last = phase
        return true
    }
}

/// 1つのウインドウ（シーン）の中身。ウインドウごとに本棚（ナビゲーション・選択・開いているノート）を持つ。
struct NotesSceneView: View {
    let store: DocumentStore
    let cards: CardLibrary
    /// 「新しいウインドウで開く」で頼まれたノート（ふつうのウインドウは nil）。
    let requestedNoteID: String?
    /// このウインドウで開いていたノート（nil: まだ覚えていない、"": 本棚を出していた）。ウインドウの復元に使う。
    @SceneStorage("notes.openNoteID") private var openNoteID: String?
    @Environment(\.scenePhase) private var scenePhase
    @State private var holder = NotesSceneHolder()

    var body: some View {
        NotesRootView(store: store, cards: cards, holder: holder, initialNote: initialNote, openNoteID: $openNoteID)
            // 画面の上（時刻の帯）と下（ホームのバーの帯）まで本棚を広げる。付けないと SwiftUI が安全な領域の内側に置き、
            // 上下の端に本棚の背景と違う色の帯が出ていた（12/22「上と下のバーが直っていない」）。
            // 中の UIKit の画面は、ウインドウの安全な領域をそのまま受け取るので、ボタンが帯に隠れることはない。
            .ignoresSafeArea()
            // 外から来たリンク・ファイルは、受け取ったウインドウを「いちばん新しい」にしてから、いちばん前のウインドウで扱う。
            .onOpenURL { url in
                NotesWindowRouter.shared.markActive(holder.split)
                if ExternalURLHandler.shared.handle(url) { return }
                _ = SharedImportCoordinator.shared.handleOpenURL(url)
            }
            // ノートを画面の端へドラッグして作ったウインドウ: そのノートを開く。
            .onContinueUserActivity(NoteWindowScene.activityType) { activity in
                guard let id = NoteWindowScene.noteID(from: activity) else { return }
                holder.split?.openNote(id: id, skipsTrashed: true)
            }
            // リンクを開くたびに新しいウインドウを作らず、今あるウインドウで受ける。
            .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
            .onChange(of: scenePhase) { _, phase in
                // このウインドウだけが裏へ回った（閉じた）時も、書きかけを確定して書き切る。
                guard phase == .background else { return }
                holder.split?.commitPendingEdits()
                store.flushAndWait()
            }
    }

    /// 最初に開くノート。覚えていた（復元）ならそれ、無ければ頼まれたノート。
    private var initialNote: NotesInitialNote? {
        if let openNoteID {
            return openNoteID.isEmpty ? nil : NotesInitialNote(id: openNoteID, restored: true)
        }
        return requestedNoteID.map { NotesInitialNote(id: $0, restored: false) }
    }
}

/// ウインドウを開いた時に開くノート。
struct NotesInitialNote: Equatable {
    var id: String
    /// 復元で開く（ロックしたノートは開かない。起動のたびに Face ID を求めないため）。
    var restored: Bool
}

/// UIKit の一覧画面を SwiftUI に載せる（ウインドウごとに1つ）。
struct NotesRootView: UIViewControllerRepresentable {
    let store: DocumentStore
    let cards: CardLibrary
    let holder: NotesSceneHolder
    let initialNote: NotesInitialNote?
    @Binding var openNoteID: String?

    func makeUIViewController(context: Context) -> LibrarySplitViewController {
        let store = store
        let split = LibrarySplitViewController(store: store, cards: cards)
        holder.split = split
        AppMenuRouter.shared.register(split)
        NotesWindowRouter.shared.register(split)
        connect(split, context: context)
        // ショートカット・URL から「このノートを開いて」が来たら、いちばん前のウインドウで開く（printnote://open）。
        ExternalOpenRouter.shared.handler = ExternalOpenRouter.libraryHandler()
        // 共有シートや「このアプリで開く」で届いたものは、いちばん前のウインドウで知らせて、取り込んだノートを開く。
        SharedImportCoordinator.shared.configure(store: store) { result in
            guard let split = NotesWindowRouter.shared.activeSplit() else { return }
            let nav = split.currentNavigation
            SharedImportCoordinator.presentResult(result, from: nav) { doc in
                nav.pushViewController(NoteEditorViewController(store: store, document: doc), animated: true)
            }
        }
        if let initialNote {
            split.openNote(id: initialNote.id, allowsUnlock: !initialNote.restored, skipsTrashed: true)
        }
        return split
    }

    func updateUIViewController(_ uiViewController: LibrarySplitViewController, context: Context) {
        connect(uiViewController, context: context)
    }

    /// 開いているノートをウインドウの復元に覚える・新しいウインドウを開く口をつなぐ。
    private func connect(_ split: LibrarySplitViewController, context: Context) {
        let binding = $openNoteID
        split.onOpenNoteChange = { id in
            let value = id ?? ""
            if binding.wrappedValue != value { binding.wrappedValue = value }
        }
        let openWindow = context.environment.openWindow
        split.openNoteWindow = { noteID in
            openWindow(id: NoteWindowScene.id, value: noteID)
        }
    }
}
