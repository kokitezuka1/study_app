import UIKit

/// ノートを開くウインドウの決まり（「新しいウインドウで開く」・ドラッグで作るウインドウ）。
enum NoteWindowScene {
    /// ノートを開くウインドウ（`WindowGroup(id:for:)`）の id。
    static let id = "note"
    /// ノートをドラッグしてウインドウにする時の NSUserActivity の種類（Info.plist の NSUserActivityTypes にも書く）。
    static let activityType = "com.kokitezuka.printnote.notes.open-note"
    static let noteIDKey = "noteID"

    /// ドラッグで渡す「このノートを開く」。
    static func activity(noteID: String, title: String) -> NSUserActivity {
        let activity = NSUserActivity(activityType: activityType)
        activity.title = title
        activity.userInfo = [noteIDKey: noteID]
        return activity
    }

    static func noteID(from activity: NSUserActivity) -> String? {
        guard activity.activityType == activityType else { return nil }
        return activity.userInfo?[noteIDKey] as? String
    }
}

/// ウインドウの状態（いちばん前のウインドウを選ぶのに使う）。
struct NotesWindowCandidate: Equatable, Sendable {
    /// 前に出ていて、操作を受けている。
    var isForegroundActive: Bool
    /// 前に出ている（操作を受けていなくてもよい）。
    var isForeground: Bool
    /// キーボードを受けるウインドウ（最後に触ったウインドウ）。
    var isKeyWindow: Bool
    /// 最後に前に来た順（大きいほど新しい）。
    var lastActivated: Int
}

/// ウインドウ（シーン）ごとの本棚をまとめる。外から来た「ノートを開いて」「取り込んだ」は、
/// すべてのウインドウではなく、いちばん前の1つ（操作中・キーのウインドウ）だけに渡す。
@MainActor
final class NotesWindowRouter {
    static let shared = NotesWindowRouter()

    private final class WeakSplit {
        weak var split: LibrarySplitViewController?
        init(_ split: LibrarySplitViewController) { self.split = split }
    }

    private var splits: [WeakSplit] = []
    private var activation: [ObjectIdentifier: Int] = [:]
    private var counter = 0
    private var observing = false

    init() {}

    /// 新しいウインドウを開けるか（iPad で複数ウインドウが使える時）。
    var canOpenNewWindows: Bool {
        UIApplication.shared.supportsMultipleScenes && windows.contains { $0.openNoteWindow != nil }
    }

    /// 新しいウインドウでノートを開く（いちばん前のウインドウの openWindow を使う。閉じたウインドウのものは使わない）。
    func openInNewWindow(noteID: String) {
        let open = activeSplit()?.openNoteWindow ?? windows.lazy.compactMap { $0.openNoteWindow }.first
        open?(noteID)
    }

    /// ウインドウの本棚ができた。
    func register(_ split: LibrarySplitViewController) {
        startObserving()
        splits.removeAll { $0.split == nil || $0.split === split }
        let live = Set(splits.compactMap(\.split).map { ObjectIdentifier($0) })
        activation = activation.filter { live.contains($0.key) }
        splits.append(WeakSplit(split))
        markActive(split)
    }

    /// このウインドウを「いちばん新しく前に来た」にする。
    func markActive(_ split: LibrarySplitViewController?) {
        guard let split else { return }
        counter += 1
        activation[ObjectIdentifier(split)] = counter
    }

    /// 生きているウインドウの本棚。
    var windows: [LibrarySplitViewController] {
        splits.compactMap(\.split)
    }

    /// いちばん前のウインドウの本棚（外からの「開いて」はここで開く）。
    func activeSplit() -> LibrarySplitViewController? {
        let live = windows
        return Self.preferredIndex(live.map(candidate(for:))).map { live[$0] }
    }

    /// 外からの「このノートを開いて」: いちばん前のウインドウだけで開く。
    func openNoteInActiveWindow(id: String, pageIndex: Int?) {
        activeSplit()?.openNote(id: id, pageIndex: pageIndex)
    }

    /// 選ぶ順: 操作中 → キーのウインドウ → 前に出ている → 最後に前に来た。
    nonisolated static func preferredIndex(_ candidates: [NotesWindowCandidate]) -> Int? {
        candidates.indices.max { rank(candidates[$0]) < rank(candidates[$1]) }
    }

    nonisolated private static func rank(_ c: NotesWindowCandidate) -> (Int, Int, Int, Int) {
        (c.isForegroundActive ? 1 : 0, c.isKeyWindow ? 1 : 0, c.isForeground ? 1 : 0, c.lastActivated)
    }

    private func candidate(for split: LibrarySplitViewController) -> NotesWindowCandidate {
        let window = split.viewIfLoaded?.window
        let state = window?.windowScene?.activationState
        return NotesWindowCandidate(
            isForegroundActive: state == .foregroundActive,
            isForeground: state == .foregroundActive || state == .foregroundInactive,
            isKeyWindow: window?.isKeyWindow ?? false,
            lastActivated: activation[ObjectIdentifier(split)] ?? 0
        )
    }

    /// ウインドウが前に来た順を覚える。
    private func startObserving() {
        guard !observing else { return }
        observing = true
        _ = NotificationCenter.default.addObserver(
            forName: UIScene.didActivateNotification, object: nil, queue: .main
        ) { [weak self] note in
            let scene = note.object as? UIWindowScene
            MainActor.assumeIsolated {
                self?.sceneDidActivate(scene)
            }
        }
    }

    private func sceneDidActivate(_ scene: UIWindowScene?) {
        guard let scene else { return }
        for split in windows where split.viewIfLoaded?.window?.windowScene === scene {
            markActive(split)
        }
    }
}

/// SwiftUI のウインドウ（シーン）から、そのウインドウの本棚を指す入れ物。
@MainActor
final class NotesSceneHolder {
    weak var split: LibrarySplitViewController?
    init() {}
}
