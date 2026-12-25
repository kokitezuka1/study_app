#if !targetEnvironment(macCatalyst)
import BackgroundTasks
#endif
import UIKit

// ホーム画面のクイックアクション（アイコンの長押し）と、裏での同期（BGAppRefreshTask）。
// どちらも App Group・権限の追加は要らない（Info.plist の UIBackgroundModes fetch と
// BGTaskSchedulerPermittedIdentifiers だけ）。SwiftUI の外枠に UIApplicationDelegateAdaptor でつなぐ。

/// SwiftUI の外枠の UIApplicationDelegate。
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        BackgroundRefresh.register()
        QuickActions.shared.updateItems()
        return true
    }

    /// ウインドウを作るとき: クイックアクションを受ける係をつなぐ。アイコンの長押しから起動したなら、その項目を覚える。
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let item = options.shortcutItem {
            QuickActions.shared.handle(item)
        }
        // 名前は nil のまま（SwiftUI の WindowGroup がウインドウを作る）。係はふつうのウインドウにだけ付ける。
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        if connectingSceneSession.role == .windowApplication {
            configuration.delegateClass = QuickActionSceneDelegate.self
        }
        return configuration
    }
}

/// 起動しているときのクイックアクション（SwiftUI のウインドウはそのまま。この係は知らせを受けるだけ）。
@MainActor
final class QuickActionSceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem) async -> Bool {
        QuickActions.shared.handle(shortcutItem)
    }
}

// MARK: - クイックアクション

/// ホーム画面のクイックアクションの項目（新規ノート・今日の復習・スキャン・今日の予定・秘書・最近のノート）。
enum QuickAction: String, CaseIterable, Sendable {
    case newNote
    case todayReview
    case scan
    case agenda
    case secretary
    case recentNote
    /// 受講予定表（ウィジェットの受講の部分から。ホーム画面の項目には出さない）。
    case sapuri

    static let typePrefix = "printnote.quick."
    static let noteIDKey = "noteID"

    var type: String { Self.typePrefix + rawValue }

    init?(type: String) {
        guard type.hasPrefix(Self.typePrefix) else { return nil }
        self.init(rawValue: String(type.dropFirst(Self.typePrefix.count)))
    }

    /// 1つの項目（画面から切り離して試せる形）。
    struct Spec: Equatable, Sendable {
        var action: QuickAction
        var title: String
        var subtitle: String?
        var symbol: String
        var noteID: String?
    }

    /// 並べる項目。最近のノートがあれば先頭に（ホーム画面は上から4つまでしか出さないことがある）。
    static func specs(recent: (id: String, title: String)?, scanAvailable: Bool) -> [Spec] {
        var specs: [Spec] = []
        if let recent, !recent.id.isEmpty {
            let title = recent.title.trimmingCharacters(in: .whitespacesAndNewlines)
            specs.append(Spec(action: .recentNote, title: title.isEmpty ? "無題のノート" : title,
                              subtitle: "最近のノート", symbol: "clock.arrow.circlepath", noteID: recent.id))
        }
        specs.append(Spec(action: .newNote, title: "新規ノート", symbol: "square.and.pencil"))
        // 今日の復習をすぐ始める（ホームの「今日の復習を始める」と同じ）。
        specs.append(Spec(action: .todayReview, title: "今日の復習", subtitle: "今日の復習を始める", symbol: "play.circle"))
        if scanAvailable {
            specs.append(Spec(action: .scan, title: "スキャン", subtitle: "スキャンして新規ノート", symbol: "doc.viewfinder"))
        }
        specs.append(Spec(action: .agenda, title: "今日の予定", symbol: "calendar"))
        specs.append(Spec(action: .secretary, title: "秘書", symbol: "person.crop.circle.badge.questionmark"))
        return specs
    }
}

/// クイックアクションを並べ、押されたらいちばん前のウインドウの本棚で開く。
@MainActor
final class QuickActions {
    static let shared = QuickActions()

    private static let recentIDKey = "quickActions.recentNoteID"
    private static let recentTitleKey = "quickActions.recentNoteTitle"

    private var pending: (action: QuickAction, noteID: String?)?
    private var waiting: Task<Void, Never>?

    /// 最近開いたノート（本棚がノートを開くたびに覚える）。
    var recent: (id: String, title: String)? {
        guard let id = UserDefaults.standard.string(forKey: Self.recentIDKey), !id.isEmpty else { return nil }
        return (id, UserDefaults.standard.string(forKey: Self.recentTitleKey) ?? "")
    }

    /// ノートを開いた（LibrarySplitViewController から）。
    func noteOpened(id: String, title: String) {
        guard recent?.id != id || recent?.title != title else { return }
        UserDefaults.standard.set(id, forKey: Self.recentIDKey)
        UserDefaults.standard.set(title, forKey: Self.recentTitleKey)
        updateItems()
    }

    /// ホーム画面の項目を作り直す。
    func updateItems() {
        UIApplication.shared.shortcutItems = QuickAction.specs(recent: recent, scanAvailable: DocumentScanner.isAvailable).map { spec -> UIApplicationShortcutItem in
            var info: [String: any NSSecureCoding]?
            if let noteID = spec.noteID { info = [QuickAction.noteIDKey: noteID as NSString] }
            return UIApplicationShortcutItem(
                type: spec.action.type, localizedTitle: spec.title, localizedSubtitle: spec.subtitle,
                icon: UIApplicationShortcutIcon(systemImageName: spec.symbol), userInfo: info
            )
        }
    }

    /// 押された項目を扱う。本棚がまだ出ていなければ（起動したばかり）、出るまで少し待つ。
    @discardableResult
    func handle(_ item: UIApplicationShortcutItem) -> Bool {
        guard let action = QuickAction(type: item.type) else { return false }
        return run(action, noteID: item.userInfo?[QuickAction.noteIDKey] as? String)
    }

    /// リンク（printnote://scan など。ウィジェット・コントロールセンターから）でも同じことをする。
    @discardableResult
    func run(_ action: QuickAction, noteID: String? = nil) -> Bool {
        pending = (action, noteID)
        waiting?.cancel()
        waiting = Task { [weak self] in
            for _ in 0..<40 {
                guard let self, !Task.isCancelled else { return }
                if self.performPending() { return }
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        return true
    }

    /// 本棚が画面に出ていれば、覚えている項目を開く。開けたら true。
    private func performPending() -> Bool {
        guard let request = pending else { return true }
        guard let split = NotesWindowRouter.shared.activeSplit(), split.viewIfLoaded?.window != nil else { return false }
        pending = nil
        // 前に出ているシートは閉じてから（アイコンから頼んだことを先にする）。
        if split.presentedViewController != nil {
            split.dismiss(animated: false)
        }
        switch request.action {
        case .newNote:
            split.createNoteFromMenu()
        case .todayReview:
            split.startTodayReview(dismissingSheets: true)
        case .scan:
            startScan(in: split)
        case .agenda:
            split.show(.agenda)
        case .secretary:
            split.show(.secretary)
        case .sapuri:
            split.show(.sapuri)
        case .recentNote:
            if let id = request.noteID, split.library.store.exists(id: id) {
                split.openNote(id: id, skipsTrashed: true)
            }
        }
        return true
    }

    private func startScan(in split: LibrarySplitViewController) {
        guard DocumentScanner.isAvailable else { return }
        let library = split.library
        DocumentScanner.present(from: split) { [weak split] images in
            guard !images.isEmpty else { return }
            Task { @MainActor in
                guard let split else { return }
                do {
                    if let document = try await DocumentScanner.createNote(from: images, in: "", library: library) {
                        split.openNote(id: document.id)
                    }
                } catch {
                    let alert = UIAlertController(title: "ノートを作れませんでした", message: error.localizedDescription, preferredStyle: .alert)
                    alert.addAction(UIAlertAction(title: "OK", style: .default))
                    split.present(alert, animated: true)
                }
            }
        }
    }
}

// MARK: - 裏での同期

/// アプリを閉じている間に、ときどき家のサーバーと送受信する（iOS が都合のよい時に起こす。間隔は約束されない）。
enum BackgroundRefresh {
    /// Info.plist の BGTaskSchedulerPermittedIdentifiers と同じ値。
    static let identifier = "com.kokitezuka.printnote.notes.sync"
    /// 次に起こしてもらう、いちばん早い時刻までの間（秒）。
    static let interval: TimeInterval = 30 * 60

    #if !targetEnvironment(macCatalyst)
    /// BGTask は Sendable でないので、メインアクターへ渡すための包み（終わりの知らせにだけ使う）。
    private struct TaskBox: @unchecked Sendable {
        let task: BGTask
    }
    #endif

    /// 起動の終わりまでに1回だけ呼ぶ（BGTaskScheduler の決まり）。Mac（Catalyst）では何もしない。
    @MainActor
    static func register() {
        #if !targetEnvironment(macCatalyst)
        // メインのキューで受ける（同期の係はメインアクターにいる）。
        _ = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { task in
            let box = TaskBox(task: task)
            let work = Task { @MainActor in
                // 次の回を先に頼んでおく（今回が途中で止められても続くように）。
                BackgroundRefresh.schedule()
                await HomeSyncController.shared?.syncNow()
                // 残りの時間で、まだ手元に無いページの画像を入れておく（時間切れになったら止まり、次の回に続きから）。
                await HomeSyncController.shared?.prefetchNow()
                box.task.setTaskCompleted(success: !Task.isCancelled)
            }
            // 時間切れの知らせはどのキューから来てもよいように、アクターに属さない形にする。
            task.expirationHandler = { @Sendable in
                work.cancel()
            }
        }
        #endif
    }

    /// 裏へ回るときに、次の同期を頼む（家のサーバーとつないでいなければ頼まない）。Mac（Catalyst）では何もしない。
    @MainActor
    static func schedule() {
        #if !targetEnvironment(macCatalyst)
        guard HomeSyncController.shared?.engine != nil else { return }
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: interval)
        try? BGTaskScheduler.shared.submit(request)
        #endif
    }
}
