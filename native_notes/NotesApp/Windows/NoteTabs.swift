import Foundation

// ノートのタブ（今のアプリの widgets/note_tab_bar.dart の NoteTabs と同じ決まり）。
// - ノートを開くとタブに加える（すでにあれば位置はそのまま）。12個を超えたら古い（左の）ほうから外す（開いているノートは外さない）。
// - ドラッグで並べ替え、×で閉じる。開いているノートのタブを閉じたら、右から順に残っているタブへ移る（無ければ本棚へ戻る）。
// - 今のアプリは端末に1つの並びだったが、こちらはウインドウ（シーン）ごとに持つ（iPad の複数ウインドウ）。
// 画面（タブの帯）は Editor/NoteTabStrip.swift。

/// 開いているノートのタブの並び（ノートの id）。値の型なので、テストで確かめる。
struct NoteTabList: Equatable, Sendable {
    /// タブの最大数（今のアプリの maxTabs と同じ）。
    static let maxTabs = 12

    private(set) var ids: [String]

    init(ids: [String] = []) {
        // 重なり・空の id は除く（保存が壊れていても、同じタブを2つ出さない）。
        var seen = Set<String>()
        self.ids = ids.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    var count: Int { ids.count }
    var isEmpty: Bool { ids.isEmpty }

    func contains(_ id: String) -> Bool { ids.contains(id) }

    /// ノートを開いた: 無ければ右に加える。多すぎたら、開いたノート以外の古いほう（左）から外す。
    mutating func open(_ id: String) {
        guard !id.isEmpty, !ids.contains(id) else { return }
        ids.append(id)
        while ids.count > Self.maxTabs, let index = ids.firstIndex(where: { $0 != id }) {
            ids.remove(at: index)
        }
    }

    /// タブを `toIndex` の位置へ動かす（ドラッグでの並べ替え。外した後の並びでの位置）。
    mutating func move(_ id: String, to toIndex: Int) {
        guard let from = ids.firstIndex(of: id) else { return }
        ids.remove(at: from)
        ids.insert(id, at: min(max(toIndex, 0), ids.count))
    }

    /// タブを閉じる。`active` が開いているノート。閉じたのが開いているノートなら、次に開くノートを返す
    /// （今のアプリと同じく、残ったタブの右から。残っていなければ nil で、本棚へ戻る）。
    @discardableResult
    mutating func close(_ id: String, active: String?) -> String? {
        ids.removeAll { $0 == id }
        guard id == active else { return nil }
        return ids.last
    }

    /// `keep` 以外のタブを閉じる（「他のタブを閉じる」）。
    mutating func closeOthers(keeping keep: String) {
        ids = ids.contains(keep) ? [keep] : []
    }

    /// 本棚に無くなったノート（消した・ゴミ箱）のタブを外す。`active` は残す（開いている画面がある）。
    mutating func retain(where exists: (String) -> Bool, active: String?) {
        ids.removeAll { $0 != active && !exists($0) }
    }
}

/// ノートのタブの設定（今のアプリの「タブ」の切り替え。書く設定の tabsVisible と同じく既定はオン）。
enum NoteTabsSettings {
    static let visibleKey = "notes.tabs.visible"
    static let didChange = Notification.Name("NoteTabsSettingsDidChange")

    static func isVisible(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: visibleKey) as? Bool ?? true
    }

    static func setVisible(_ visible: Bool, _ defaults: UserDefaults = .standard) {
        defaults.set(visible, forKey: visibleKey)
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// タブを左に縦に並べるか（既定は上に横に並べる）。
    static let leftKey = "notes.tabs.left"

    static func isLeft(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: leftKey)
    }

    static func setLeft(_ left: Bool, _ defaults: UserDefaults = .standard) {
        defaults.set(left, forKey: leftKey)
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// タブの幅を、タブの数に合わせて縮めるか（既定は一定の大きさ）。
    static let shrinkKey = "notes.tabs.shrink"

    static func shrinks(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: shrinkKey)
    }

    static func setShrinks(_ shrink: Bool, _ defaults: UserDefaults = .standard) {
        defaults.set(shrink, forKey: shrinkKey)
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// 広い画面で、タブの帯をいちばん上（道具の代わり）に、道具をその下に置くか（既定はそう。本人の希望）。
    static let tabsOnTopKey = "notes.tabs.onTop"

    static func tabsOnTop(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: tabsOnTopKey) as? Bool ?? true
    }

    static func setTabsOnTop(_ on: Bool, _ defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: tabsOnTopKey)
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// タブの帯と道具の帯を、両方とも隠すか（書くことだけに集中するモード）。
    static let chromeHiddenKey = "notes.editor.chromeHidden"

    static func chromeHidden(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: chromeHiddenKey)
    }

    static func setChromeHidden(_ hidden: Bool, _ defaults: UserDefaults = .standard) {
        defaults.set(hidden, forKey: chromeHiddenKey)
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// 設定の一覧に出す今の値。
    static func summary(_ defaults: UserDefaults = .standard) -> String {
        guard isVisible(defaults) else { return "表示しない" }
        return isLeft(defaults) ? "左に並べる" : "上に並べる"
    }
}

/// ウインドウごとのタブの並びの保存（UserDefaults。ウインドウはシーンの persistentIdentifier で見分ける）。
///
/// ウインドウを閉じても iOS からは知らせが来ないことがあるので、最後に書いた順に `maxWindows` 個だけ残す。
@MainActor
final class NoteTabStore {
    static let shared = NoteTabStore()
    /// 覚えておくウインドウの数。
    static let maxWindows = 16
    static let defaultsKey = "notes.openTabs.v1"
    static let orderKey = "notes.openTabs.v1.order"
    /// 並びが変わった（userInfo["window"] にウインドウの id）。同じウインドウの別の画面が帯を描き直す。
    static let didChange = Notification.Name("NoteTabStoreDidChange")

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// そのウインドウのタブの並び。
    func tabs(forWindow window: String) -> NoteTabList {
        let all = defaults.dictionary(forKey: Self.defaultsKey) ?? [:]
        return NoteTabList(ids: all[window] as? [String] ?? [])
    }

    /// そのウインドウのタブの並びを書く（空なら消す）。
    func setTabs(_ list: NoteTabList, forWindow window: String) {
        var all = defaults.dictionary(forKey: Self.defaultsKey) ?? [:]
        var order = (defaults.array(forKey: Self.orderKey) as? [String]) ?? []
        order.removeAll { $0 == window }
        if list.isEmpty {
            all[window] = nil
        } else {
            all[window] = list.ids
            order.append(window)
        }
        // 古いウインドウの並びを捨てる。
        while order.count > Self.maxWindows {
            let dropped = order.removeFirst()
            all[dropped] = nil
        }
        // 順番に無い（壊れた）ものも捨てる。
        let kept = Set(order)
        all = all.filter { kept.contains($0.key) }
        defaults.set(all, forKey: Self.defaultsKey)
        defaults.set(order, forKey: Self.orderKey)
        NotificationCenter.default.post(name: Self.didChange, object: self, userInfo: ["window": window])
    }

    /// そのウインドウの並びを変える。
    func update(window: String, _ change: (inout NoteTabList) -> Void) {
        var list = tabs(forWindow: window)
        let before = list
        change(&list)
        guard list != before else { return }
        setTabs(list, forWindow: window)
    }
}
