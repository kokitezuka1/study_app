import Foundation

/// アプリの中の単語帳（Documents/cards）。CardStore を持ち、変わったら少し待って保存する。
@MainActor
final class CardLibrary {
    static let deviceKey = "cards.device"
    static let saveDelayNanoseconds: UInt64 = 800_000_000

    let store: CardStore
    let folder: URL
    private var saveTask: Task<Void, Never>?
    /// 画面に知らせる（一覧の数を直すなど）。
    var onChange: (() -> Void)?

    init(folder: URL, defaults: UserDefaults = .standard) {
        self.folder = folder
        store = CardStore(device: Self.deviceName(defaults))
        try? store.load(from: folder)
        store.onChange = { [weak self] in self?.changed() }
    }

    static func defaultFolder() throws -> URL {
        try FileManager.default
            .url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("cards", isDirectory: true)
    }

    /// 覚え具合を書く端末の名前。最初に作って覚えておく（今のアプリの端末名とぶつからないよう swift- を付ける）。
    static func deviceName(_ defaults: UserDefaults) -> String {
        if let name = defaults.string(forKey: deviceKey), !name.isEmpty { return name }
        let name = "swift-" + UUID().uuidString.prefix(8).lowercased()
        defaults.set(name, forKey: deviceKey)
        return name
    }

    private func changed() {
        onChange?()
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.saveDelayNanoseconds)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// 予定している保存を今すぐ行う（裏へ回る前など）。
    func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        try? store.save(to: folder)
    }
}
