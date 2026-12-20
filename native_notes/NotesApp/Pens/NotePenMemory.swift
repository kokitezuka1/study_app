import Foundation

/// ノートごとに、最後に使ったペンの太さ・色・濃さと、選んでいたペンを覚える。
/// この端末の中だけ（UserDefaults。同期しない）。ノートを開き直す・タブで戻ると、そのノートの時の状態に戻す。
/// ペンそのもの（並び・種類）は今まで通りアプリ全体で1つ。覚えるのは各ペンの太さ・色・濃さだけ。
@MainActor
enum NotePenMemory {
    struct PenState: Codable, Equatable {
        var size: Double
        var color: Int
        var opacity: Double
    }

    struct Entry: Codable {
        var pens: [String: PenState]
        var activePenID: String?
        var touched: Date
    }

    private static let key = "notes.penMemory.v1"
    /// 覚えておくノートの数（古く触ったものから忘れる）。
    private static let limit = 400
    private static var cache: [String: Entry]?
    private static var saveScheduled = false

    static func entry(for noteID: String) -> Entry? {
        load()[noteID]
    }

    /// いまのペンの状態を、そのノートの分として覚える（書き込みは少し待ってまとめる。太さのスライダー対策）。
    static func record(noteID: String, pens: [PenSettings], activePenID: String?) {
        var all = load()
        var states: [String: PenState] = [:]
        for pen in pens {
            states[pen.id] = PenState(size: pen.size, color: pen.color, opacity: pen.opacity)
        }
        if let old = all[noteID], old.pens == states, old.activePenID == activePenID { return }
        all[noteID] = Entry(pens: states, activePenID: activePenID, touched: Date())
        if all.count > limit {
            let oldest = all.sorted { $0.value.touched < $1.value.touched }.prefix(all.count - limit)
            for (id, _) in oldest { all.removeValue(forKey: id) }
        }
        cache = all
        scheduleSave()
    }

    static func forget(noteID: String) {
        var all = load()
        guard all.removeValue(forKey: noteID) != nil else { return }
        cache = all
        scheduleSave()
    }

    private static func load() -> [String: Entry] {
        if let cache { return cache }
        var loaded: [String: Entry] = [:]
        if let data = UserDefaults.standard.data(forKey: key),
           let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            loaded = decoded
        }
        cache = loaded
        return loaded
    }

    private static func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            MainActor.assumeIsolated {
                saveScheduled = false
                guard let cache, let data = try? JSONEncoder().encode(cache) else { return }
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }
}
