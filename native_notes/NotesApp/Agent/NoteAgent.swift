import UIKit

/// エージェントを開くときに渡すもの（どのノート・ページから開いたか、と使う部品）。
/// 部品を省略すると、アプリの本物（秘書と同じノートの置き場所・命令の表・自宅サーバーの AI・履歴）を使う。
@MainActor
struct AgentContext {
    var noteID: String?
    /// 見ているページ（0から）。
    var pageIndex: Int?
    /// 選んでいる文字（あれば）。
    var selectedText: String?

    var repo: SecretaryNoteRepository
    var history: AgentHistoryStore
    var model: any AgentLanguageModel
    /// 命令の表（毎回の依頼の始めに読み直す。表に命令が増えれば、そのまま使える）。
    var registry: @MainActor () -> SecretaryActionRegistry
    /// 今の権限のモード（命令ごとに読み直す。途中で設定を変えても効く）。
    var mode: @MainActor () -> AgentPermissionMode
    /// 読む・書く直前に呼ぶ（編集画面の、まだ書いていない保存を書き切る）。
    var prepare: @MainActor () -> Void
    /// ページの絵（JPEG）を作る。ページごとに1つ、作れなければ nil。描くのは裏で（画面を止めない）。
    var pageImages: @MainActor (_ noteID: String, _ pages: [StudyPage]) async -> [Data?]
    var clock: () -> Date

    init(noteID: String? = nil,
         pageIndex: Int? = nil,
         selectedText: String? = nil,
         repo: SecretaryNoteRepository? = nil,
         history: AgentHistoryStore? = nil,
         model: (any AgentLanguageModel)? = nil,
         registry: (@MainActor () -> SecretaryActionRegistry)? = nil,
         mode: (@MainActor () -> AgentPermissionMode)? = nil,
         prepare: (@MainActor () -> Void)? = nil,
         pageImages: (@MainActor (_ noteID: String, _ pages: [StudyPage]) async -> [Data?])? = nil,
         clock: (() -> Date)? = nil) {
        self.noteID = noteID
        self.pageIndex = pageIndex
        self.selectedText = selectedText
        self.repo = repo ?? AgentContext.defaultRepository()
        self.history = history ?? AgentHistoryStore.shared
        self.model = model ?? HomeServerAgentModel()
        self.registry = registry ?? { SecretaryActionRegistry.standard() }
        self.mode = mode ?? { AgentSettings.mode() }
        self.prepare = prepare ?? { _ = AppServices.shared?.store.flushAndWait() }
        self.pageImages = pageImages ?? { noteID, pages in await AgentPageImages.render(noteID: noteID, pages: pages) }
        self.clock = clock ?? { Date() }
    }

    /// 秘書と同じノートの置き場所（書くと、開いている編集画面と一覧が読み直す）。
    static func defaultRepository() -> SecretaryNoteRepository {
        if let services = AppServices.shared {
            return services.secretary.repo
        }
        return InMemorySecretaryRepository()
    }
}

/// エージェントの入口（編集画面・本棚から使う）。
@MainActor
enum NoteAgent {
    /// エージェントの画面（ナビゲーションつきのシート。半分から引き上げられる）。
    static func make(context: AgentContext) -> UINavigationController {
        let controller = AgentViewController(engine: AgentEngine(context: context))
        let navigation = UINavigationController(rootViewController: controller)
        navigation.modalPresentationStyle = .pageSheet
        if let sheet = navigation.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.selectedDetentIdentifier = .large
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
        }
        return navigation
    }

    /// 変更の履歴（シート）。
    static func makeHistory(history: AgentHistoryStore? = nil,
                            repo: SecretaryNoteRepository? = nil) -> UINavigationController {
        let controller = AgentHistoryViewController(history: history ?? AgentHistoryStore.shared,
                                                    repo: repo ?? AgentContext.defaultRepository())
        controller.showsCloseButton = true
        let navigation = UINavigationController(rootViewController: controller)
        navigation.modalPresentationStyle = .pageSheet
        if let sheet = navigation.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        return navigation
    }

    /// エージェントの設定（シート）。
    static func makeSettings() -> UINavigationController {
        let controller = AgentSettingsViewController()
        controller.showsCloseButton = true
        let navigation = UINavigationController(rootViewController: controller)
        navigation.modalPresentationStyle = .formSheet
        return navigation
    }

    /// まだ戻していない、いちばん新しい依頼の文（編集画面のメニューの題に使う。無ければ nil）。
    static var lastUndoableRequest: String? {
        AgentHistoryStore.shared.lastUndoableRun?.request
    }

    /// いちばん新しい依頼の変更を、まとめて元に戻す。戻したら結果の文、戻すものが無ければ nil。失敗なら例外。
    @discardableResult
    static func undoLast(repo: SecretaryNoteRepository? = nil) throws -> String? {
        AppServices.shared?.store.flushAndWait()
        let history = AgentHistoryStore.shared
        guard let run = try history.undoLastRun(repo: repo ?? AgentContext.defaultRepository(), now: Date()) else { return nil }
        return "「\(AgentPrompt.clip(run.request, 30))」の変更を元に戻しました"
    }
}
