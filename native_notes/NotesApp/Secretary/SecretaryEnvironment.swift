import UIKit

/// 秘書の部品をまとめて持つ（会話のサービス・命令の受け口・通り道）。アプリに1つ。
/// サーバーの設定が変わったら `reconnect()` で通り道を作り直す。
@MainActor
final class SecretaryEnvironment {
    /// アプリの外枠が `bootstrap` で作ったもの。
    private(set) static var shared: SecretaryEnvironment?

    let service: SecretaryService
    private(set) var actions: SecretaryActionCenter?
    let repo: SecretaryNoteRepository
    /// 画面を開く口（命令 `open` 用）。外枠が付ける。
    var openHandler: (@MainActor (SecretaryObject) throws -> Void)? {
        didSet { actions?.openHandler = openHandler }
    }
    /// 命令の受け口の用意（確認なしの設定・控えの置き場所など）。通り道を作り直すたびに当てる。
    var configure: (@MainActor (SecretaryActionCenter) -> Void)? {
        didSet { if let actions { configure?(actions) } }
    }
    private let makeTransport: @MainActor () -> SecretaryTransport?
    private let registry: @MainActor () -> SecretaryActionRegistry

    init(repo: SecretaryNoteRepository,
         cacheURL: URL? = SecretaryService.defaultCacheURL(),
         makeTransport: @escaping @MainActor () -> SecretaryTransport? = { SecretaryConnectionSettings.makeTransport() },
         registry: @escaping @MainActor () -> SecretaryActionRegistry = { SecretaryActionRegistry.standard() }) {
        self.repo = repo
        self.makeTransport = makeTransport
        self.registry = registry
        self.service = SecretaryService(transport: nil, cacheURL: cacheURL)
        reconnect()
    }

    /// アプリの起動時に1度呼ぶ。ノートの置き場所を渡す。
    @discardableResult
    static func bootstrap(store: DocumentStore) -> SecretaryEnvironment {
        if let shared { return shared }
        let env = SecretaryEnvironment(repo: DocumentStoreSecretaryRepository(store: store))
        let undoStore = SecretaryUndoStore(directory: SecretaryUndoStore.defaultDirectory())
        let versions = NoteHistory.store(for: store)
        env.configure = { center in
            center.autoRun = .shared
            center.isLocked = { NoteLock.shared.isLocked($0) }
            center.lockedIDs = { NoteLockStore().lockedIDs() }
            center.lockChange = NoteLockStore.didChange
            center.undoStore = undoStore
            center.activity = .shared
            // 中身を変える直前の版を、ノートの履歴にも残す（「⋯ › 履歴から復元」で、ノートごと戻せる）。
            center.keepVersion = { versions.saveBeforeSecretaryInBackground($0) }
        }
        shared = env
        SecretaryRunNotice.shared.start(environment: env)
        return env
    }

    /// サーバーにつながる設定があるか。
    var isConnected: Bool { service.transport != nil }

    /// 設定から通り道を作り直す（空なら端末の中だけ）。
    func reconnect() {
        actions?.stop()
        actions = nil
        let transport = makeTransport()
        service.transport = transport
        if let transport {
            let center = SecretaryActionCenter(transport: transport, repo: repo, registry: registry())
            center.openHandler = openHandler
            configure?(center)
            actions = center
            Task { await center.start() }
            Task { await self.service.refresh() }
        }
        NotificationCenter.default.post(name: SecretaryService.didChange, object: service)
    }

    /// 印の数（見ていない声かけ + 承認待ち + 確認を待っている命令）。
    var badgeCount: Int { service.badgeCount + (actions?.pending.count ?? 0) }
}

/// 秘書の入口（アプリの外枠・一覧・編集画面から使う）。
@MainActor
enum Secretary {
    /// 秘書の画面（ナビゲーションつき）。シートでも全画面でも出せる。
    static func makeViewController(environment: SecretaryEnvironment) -> UIViewController {
        let nav = UINavigationController(rootViewController: SecretaryViewController(environment: environment))
        nav.navigationBar.prefersLargeTitles = false
        return nav
    }

    /// 秘書の画面を、iPad は大きめのシート（半分から引き上げられる）で出す。
    static func present(from presenter: UIViewController, environment: SecretaryEnvironment) {
        let vc = makeViewController(environment: environment)
        vc.modalPresentationStyle = .pageSheet
        if let sheet = vc.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
        }
        presenter.present(vc, animated: true)
    }

    /// 画面の右下に秘書ボタンを置く（押すと秘書の画面）。置いたボタンを返す。
    @discardableResult
    static func installDock(in host: UIViewController, environment: SecretaryEnvironment) -> SecretaryDockButton {
        let button = SecretaryDockButton(environment: environment)
        button.install(in: host.view)
        button.onOpen = { [weak host] in
            guard let host else { return }
            present(from: host, environment: environment)
        }
        return button
    }
}
