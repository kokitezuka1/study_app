import AVFoundation
import Foundation

/// 朝の学校連絡の音声（家のサーバーが毎朝 kv `morningAudio` と blobs に置く）。
struct MorningAudioInfo: Equatable, Sendable {
    /// 音声の日付（YYYY-MM-DD、日本時間）。
    var date: String
    /// blobs のキー（morning-audio/YYYY-MM-DD.m4a）。
    var key: String
    var title: String = ""
    var size: Int = 0
    /// サーバーに残っている日付（直近7日分）。
    var history: [String] = []

    /// kv の `data` の値から読む（形が違えば nil）。
    static func from(_ raw: Any?) -> MorningAudioInfo? {
        guard let map = raw as? [String: Any],
              let date = map["date"] as? String, !date.isEmpty,
              let key = map["key"] as? String, !key.isEmpty else { return nil }
        let size = (map["size"] as? NSNumber)?.intValue ?? 0
        let history = (map["history"] as? [Any] ?? []).compactMap { $0 as? String }.filter { !$0.isEmpty }
        return MorningAudioInfo(date: date, key: key, title: map["title"] as? String ?? "", size: size, history: history)
    }

    /// その日の音声の blobs のキー。
    static func keyFor(_ date: String) -> String { "morning-audio/\(date).m4a" }

    /// 音声の長さの目安（分）。NotebookLM の音声は 256kbps（およそ 1.9MB で1分）。
    static func minutes(size: Int) -> Int {
        min(60, max(1, Int((Double(size) / 1_920_000).rounded())))
    }
}

/// 朝の提案（「流しますか?」）を、その日のうちに何を選んだか。端末の中だけに覚える（サーバーには書かない）。
struct MorningAudioPromptState: Codable, Equatable, Sendable {
    var date = ""
    var shown = 0
    /// "listen"・"skip"。「あとで」は覚えない（次に開いたときにまた出す）。
    var choice = ""
}

enum MorningAudioPromptRule {
    /// 「あとで」を選べる回数（その日のうち）。
    static let maxPrompts = 3

    /// 今朝の提案を出すか。今日の音声があり、朝（4:00〜正午）で、今日はまだ「聞く」「今日はいい」を選んでおらず、
    /// 出した回数が maxPrompts 未満。
    static func shouldPrompt(infoDate: String?, state: MorningAudioPromptState, now: Date, calendar: Calendar) -> Bool {
        let today = ReminderSchedule.dateKey(now, calendar: calendar)
        guard infoDate == today else { return false }
        let hour = calendar.component(.hour, from: now)
        guard hour >= 4, hour < 12 else { return false }
        guard state.date == today else { return true }
        guard state.choice.isEmpty else { return false }
        return state.shown < maxPrompts
    }

    /// 提案を出した後の状態。
    static func afterShown(_ state: MorningAudioPromptState, today: String) -> MorningAudioPromptState {
        MorningAudioPromptState(date: today, shown: (state.date == today ? state.shown : 0) + 1, choice: "")
    }

    /// 「聞く」「今日はいい」を選んだ後の状態。
    static func afterChoice(_ state: MorningAudioPromptState, choice: String, today: String) -> MorningAudioPromptState {
        var next = state
        next.date = today
        next.choice = choice
        return next
    }

    /// 選べる日付（新しい順・重なりなし）。
    static func dates(_ info: MorningAudioInfo?) -> [String] {
        guard let info else { return [] }
        return Array(Set(info.history + [info.date])).sorted(by: >)
    }
}

/// 朝の音声の、取得・再生（今のアプリの MorningAudio）。
///
/// 取ってきた音声は Application Support/morning_audio に置き（新しい7日分）、再生位置は
/// UserDefaults の `morningAudioPos:{日付}`（ミリ秒）、速さは `morningAudioSpeed` に覚える。
@MainActor
final class MorningAudio {
    static let shared = MorningAudio()
    static let didChange = Notification.Name("PrintNoteMorningAudioDidChange")
    static let speeds: [Float] = [1.0, 1.25, 1.5]
    private static let promptKey = "morningAudioPrompt"
    private static let speedKey = "morningAudioSpeed"
    /// 端末に置く音声の数。
    static let keepCount = 7

    private let defaults: UserDefaults
    private let directory: URL
    var makeClient: @MainActor () -> NotifyHomeServerClient = { NotifyHomeServerClient() }

    private(set) var info: MorningAudioInfo?
    /// いま読み込んでいる（再生中の）音声の日付。
    private(set) var playingDate: String?
    private(set) var error: String?
    private(set) var player: AVAudioPlayer?
    private var downloading: Set<String> = []
    private var pending: [String: Task<URL?, Never>] = [:]
    private var saveTimer: Timer?
    private var sessionReady = false

    init(defaults: UserDefaults = .standard, directory: URL? = nil) {
        self.defaults = defaults
        self.directory = directory ?? Self.defaultDirectory()
    }

    private static func defaultDirectory() -> URL {
        let base = (try? FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true))
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("morning_audio", isDirectory: true)
    }

    private func changed() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    func isDownloading(_ date: String) -> Bool { downloading.contains(date) }

    /// 選べる日付（新しい順）。
    var dates: [String] { MorningAudioPromptRule.dates(info) }

    var isPlaying: Bool { player?.isPlaying ?? false }

    // MARK: サーバーの情報

    /// サーバーの kv `morningAudio` を読む（読めなければ前のまま）。
    @discardableResult
    func refresh() async -> MorningAudioInfo? {
        let client = makeClient()
        guard client.settings.hasSync else { return info }
        do {
            let data = try await client.kvRecordData("morningAudio")
            if let next = MorningAudioInfo.from(NotifyHomeServerClient.kvValue(from: data)) {
                info = next
                changed()
            }
        } catch {
            // つながらないときは前のまま。
        }
        return info
    }

    // MARK: 提案

    private var promptState: MorningAudioPromptState {
        get {
            guard let data = defaults.data(forKey: Self.promptKey),
                  let state = try? JSONDecoder().decode(MorningAudioPromptState.self, from: data) else { return .init() }
            return state
        }
        set {
            if let data = try? JSONEncoder().encode(newValue) { defaults.set(data, forKey: Self.promptKey) }
        }
    }

    func shouldPrompt(now: Date = Date()) -> Bool {
        MorningAudioPromptRule.shouldPrompt(
            infoDate: info?.date, state: promptState, now: now, calendar: ReminderSchedule.localCalendar()
        )
    }

    func markShown(now: Date = Date()) {
        promptState = MorningAudioPromptRule.afterShown(promptState, today: ReminderSchedule.dateKey(now, calendar: ReminderSchedule.localCalendar()))
    }

    func choose(_ choice: String, now: Date = Date()) {
        promptState = MorningAudioPromptRule.afterChoice(
            promptState, choice: choice, today: ReminderSchedule.dateKey(now, calendar: ReminderSchedule.localCalendar())
        )
    }

    // MARK: 取得

    private func fileURL(_ date: String) -> URL {
        directory.appendingPathComponent("\(date).m4a")
    }

    /// 取ってある音声（大きさがサーバーと違えば作り直されたので消して nil）。
    func cached(_ date: String) -> URL? {
        let url = fileURL(date)
        let size = ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
        guard size > 0 else { return nil }
        let expected = info?.date == date ? (info?.size ?? 0) : 0
        if expected > 0, size != expected {
            if playingDate == date { return url }
            try? FileManager.default.removeItem(at: url)
            return nil
        }
        return url
    }

    /// その日の音声を端末に取ってくる（取ってあればそれ）。失敗したら nil で `error` に理由。
    @discardableResult
    func download(_ date: String) async -> URL? {
        if let task = pending[date] { return await task.value }
        let task = Task<URL?, Never> { [weak self] in
            guard let self else { return nil }
            return await self.performDownload(date)
        }
        pending[date] = task
        let result = await task.value
        pending[date] = nil
        return result
    }

    private func performDownload(_ date: String) async -> URL? {
        if let have = cached(date) { return have }
        let client = makeClient()
        guard client.settings.hasSync else {
            error = HomeServerProblem.missing(["家のサーバーのアドレスか「合言葉」"]).currentMessage
            changed()
            return nil
        }
        downloading.insert(date)
        error = nil
        changed()
        defer {
            downloading.remove(date)
            changed()
        }
        let key = info?.date == date ? (info?.key ?? MorningAudioInfo.keyFor(date)) : MorningAudioInfo.keyFor(date)
        do {
            guard let data = try await client.downloadBlob(key), !data.isEmpty else {
                error = "この日の音声はサーバーにありません"
                return nil
            }
            let directory = self.directory
            let target = fileURL(date)
            let keep = Self.keepCount
            let saved = await Task.detached(priority: .utility) {
                MorningAudio.write(data, to: target, directory: directory, keep: keep)
            }.value
            if !saved { error = "音声を保存できませんでした" }
            return saved ? target : nil
        } catch {
            let reason = HomeServerProblem.classify(error)?.currentMessage
            self.error = "音声を取得できませんでした" + (reason.map { "。\($0)" } ?? "")
            return nil
        }
    }

    /// 書いて（途中のファイルを経て）、古いものを消す。
    nonisolated static func write(_ data: Data, to target: URL, directory: URL, keep: Int) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            let part = target.appendingPathExtension("part")
            try data.write(to: part, options: .atomic)
            try? fm.removeItem(at: target)
            try fm.moveItem(at: part, to: target)
        } catch {
            return false
        }
        prune(directory: directory, keep: keep)
        return true
    }

    /// 新しい `keep` 個（ファイル名＝日付の新しい順）だけを残す。
    nonisolated static func prune(directory: URL, keep: Int) {
        let files = ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "m4a" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
        for file in files.dropFirst(keep) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    // MARK: 再生

    var speed: Float {
        let value = defaults.float(forKey: Self.speedKey)
        return value > 0 ? value : 1.0
    }

    /// 取ってきてから、前回の位置から再生する。
    @discardableResult
    func play(_ date: String) async -> Bool {
        if playingDate != date {
            var file = cached(date)
            if file == nil { file = await download(date) }
            guard let file else {
                if error == nil { error = "自宅サーバーにつながっていません" }
                changed()
                return false
            }
            saveNow()
            do {
                configureSession()
                let next = try AVAudioPlayer(contentsOf: file)
                next.enableRate = true
                next.rate = speed
                next.prepareToPlay()
                let position = defaults.integer(forKey: positionKey(date))
                // 最後まで聞いた（残り10秒未満）ものは頭から。
                if position > 0, next.duration * 1000 - Double(position) > 10_000 {
                    next.currentTime = Double(position) / 1000
                }
                player?.stop()
                player = next
            } catch {
                self.error = "音声を再生できませんでした"
                changed()
                return false
            }
            playingDate = date
            error = nil
            saveTimer?.invalidate()
            saveTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
                Task { @MainActor in MorningAudio.shared.saveNow() }
            }
        }
        player?.play()
        changed()
        return true
    }

    func pause() {
        player?.pause()
        saveNow()
        changed()
    }

    /// 位置を変える（0 から長さの間に収める）。
    func seek(to seconds: TimeInterval) {
        guard let player else { return }
        player.currentTime = min(max(0, seconds), player.duration)
        saveNow()
        changed()
    }

    func skip(by seconds: TimeInterval) {
        guard let player else { return }
        seek(to: player.currentTime + seconds)
    }

    func setSpeed(_ value: Float) {
        player?.rate = value
        defaults.set(value, forKey: Self.speedKey)
        changed()
    }

    private func positionKey(_ date: String) -> String { "morningAudioPos:\(date)" }

    /// ほかのアプリの音を止め、画面を消しても・消音スイッチでも流れるようにする（話し声の再生）。
    private func configureSession() {
        guard !sessionReady else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)
        sessionReady = true
    }

    func saveNow() {
        guard let date = playingDate, let player else { return }
        defaults.set(Int(player.currentTime * 1000), forKey: positionKey(date))
    }
}
