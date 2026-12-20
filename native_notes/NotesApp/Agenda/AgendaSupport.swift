import Foundation

// 予定・課題・サプリ・目標・朝のまとめで共通に使うもの。
// 保存は今のアプリ（Hive の settings 箱）と同じキー名で、家のサーバーの kv とも同じ形。

extension Notification.Name {
    /// 予定まわりのデータ（予定・チェック・問題・受講予定表・目標・ブリーフ）が変わった。
    static let agendaDataChanged = Notification.Name("PrintNoteAgendaDataChanged")
}

// MARK: - JSON の読み方（Dart の `x is String ? x : ''` などと同じゆるさ）

extension JSONValue {
    /// 文字ならそのまま、ほかは空。
    var str: String { stringValue ?? "" }

    /// 数なら整数に（小数は切り捨て）、ほかは nil。
    var int: Int? { intValue }

    /// 文字の配列（空白だけの項目は除き、前後の空白を取る）。
    var trimmedStrings: [String] {
        (arrayValue ?? []).compactMap { v -> String? in
            guard let s = v.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
            return s
        }
    }

    /// `{"a": "x", "b": 1}` → `["a": "x", "b": "1"]`（Dart の `'${e.value}'` と同じ）。
    var stringMap: [String: String] {
        guard let o = objectValue else { return [:] }
        var out: [String: String] = [:]
        for (k, v) in o { out[k] = v.plainText }
        return out
    }

    /// Dart の `'$v'` に近い文字列。
    var plainText: String {
        switch self {
        case .string(let s): return s
        case .number(let n): return n == n.rounded() && abs(n) < 1e15 ? String(Int(n)) : String(n)
        case .bool(let b): return b ? "true" : "false"
        case .null: return "null"
        case .array, .object:
            guard let data = try? JSONEncoder().encode(self) else { return "" }
            return String(decoding: data, as: UTF8.self)
        }
    }

    static func from(_ map: [String: String]) -> JSONValue {
        .object(map.mapValues { .string($0) })
    }

    // subscript(key:) は Sync/SyncJSON.swift にある同じものを使う
}

// MARK: - 日付と時刻

enum AgendaTime {
    /// YYYY-MM-DD（端末の日付）。今のアプリの AgendaService.dateKey と同じ。
    static func dateKey(_ date: Date, calendar: Calendar = .current) -> String {
        CardDates.dateKey(date, calendar: calendar)
    }

    /// YYYY-MM-DD をその日の 0 時に。読めなければ nil。
    static func day(_ key: String, calendar: Calendar = .current) -> Date? {
        let p = key.prefix(10).split(separator: "-")
        guard p.count == 3, let y = Int(p[0]), let m = Int(p[1]), let d = Int(p[2]),
              (1...12).contains(m), (1...31).contains(d) else { return nil }
        return calendar.date(from: DateComponents(year: y, month: m, day: d))
    }

    static func addDays(_ key: String, _ days: Int, calendar: Calendar = .current) -> String {
        guard let d = day(key, calendar: calendar),
              let moved = calendar.date(byAdding: .day, value: days, to: d) else { return key }
        return dateKey(moved, calendar: calendar)
    }

    /// 「12/3」。形が違えばそのまま。
    static func monthDay(_ key: String) -> String {
        let p = key.split(separator: "-", omittingEmptySubsequences: false)
        guard p.count == 3 else { return key }
        let m = Int(p[1]).map(String.init) ?? String(p[1])
        let d = Int(p[2]).map(String.init) ?? String(p[2])
        return "\(m)/\(d)"
    }

    static let weekdays = ["日", "月", "火", "水", "木", "金", "土"]

    /// 「2026年12月18日(金)」。
    static func longDate(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .weekday], from: date)
        let w = weekdays[((c.weekday ?? 1) - 1 + 7) % 7]
        return "\(c.year ?? 0)年\(c.month ?? 0)月\(c.day ?? 0)日(\(w))"
    }

    /// Dart の `DateTime.now().toIso8601String()` と同じ形（ローカル時刻、Z なし、マイクロ秒まで）。
    static func localISO(_ date: Date, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second, .nanosecond], from: date)
        return String(
            format: "%04d-%02d-%02dT%02d:%02d:%02d.%06d",
            c.year ?? 0, c.month ?? 0, c.day ?? 0, c.hour ?? 0, c.minute ?? 0, c.second ?? 0,
            (c.nanosecond ?? 0) / 1000
        )
    }

    /// Dart の `DateTime.now().toUtc().toIso8601String()` と同じ形（Z 付き、マイクロ秒まで）。
    static func utcISO(_ date: Date) -> String {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? .current
        return localISO(date, calendar: utc) + "Z"
    }

    /// ISO の文字列（Z 付き・Z 無し・日付だけ）を読む。
    static func parse(_ text: String, calendar: Calendar = .current) -> Date? {
        let t = text.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { return nil }
        if t.count == 10, let d = day(t, calendar: calendar) { return d }
        if let d = NoteJSON.parseDate(t) { return d }
        // 小数の桁が多い・少ない形（Dart はマイクロ秒まで書く）を、ミリ秒にそろえて読み直す。
        if let dot = t.firstIndex(of: ".") {
            let head = t[..<dot]
            var rest = t[t.index(after: dot)...]
            var digits = ""
            while let ch = rest.first, ch.isNumber {
                digits.append(ch)
                rest = rest.dropFirst()
            }
            let ms = String((digits + "000").prefix(3))
            return NoteJSON.parseDate("\(head).\(ms)\(rest)")
        }
        return nil
    }

    /// 今のアプリの `_ms`: nil は -1、読めなければ 0、読めればエポックのミリ秒。
    static func ms(_ iso: String?) -> Int64 {
        guard let iso else { return -1 }
        return parse(iso)?.millis ?? 0
    }

    /// "8:30" → 510。読めなければ nil。
    static func minutes(_ hhmm: String) -> Int? {
        let t = hhmm.trimmingCharacters(in: .whitespaces)
        let parts = t.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, let h = Int(parts[0].prefix(2)), parts[0].count <= 2 else { return nil }
        let mm = parts[1].prefix(2)
        guard mm.count == 2, let m = Int(mm) else { return nil }
        return h * 60 + m
    }
}

// MARK: - 端末の中の保存（Hive の settings 箱の代わり）

/// キーと JSON の値の保存。今のアプリの settings 箱と同じキー名で持つ。
@MainActor
protocol AgendaKVStore: AnyObject {
    func value(_ key: String) -> JSONValue?
    /// nil で消す。
    func set(_ value: JSONValue?, for key: String)
    var allKeys: [String] { get }
}

/// テスト用・一時用の、メモリだけの保存。
@MainActor
final class InMemoryAgendaKVStore: AgendaKVStore {
    private(set) var values: [String: JSONValue]

    init(_ values: [String: JSONValue] = [:]) { self.values = values }

    func value(_ key: String) -> JSONValue? { values[key] }
    func set(_ value: JSONValue?, for key: String) { values[key] = value }
    var allKeys: [String] { Array(values.keys) }
}

/// Documents/agenda/kv.json に1つの JSON で持つ。変わってから少し待って、裏の直列キューで書く。
@MainActor
final class FileAgendaKVStore: AgendaKVStore {
    static let saveDelayNanoseconds: UInt64 = 400_000_000

    let fileURL: URL
    private var values: [String: JSONValue] = [:]
    private var saveTask: Task<Void, Never>?
    private let writer = AgendaFileWriter()

    init(fileURL: URL) {
        self.fileURL = fileURL
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: JSONValue].self, from: data) {
            values = decoded
        }
    }

    static func defaultFileURL() throws -> URL {
        try FileManager.default
            .url(for: .documentDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("agenda", isDirectory: true)
            .appendingPathComponent("kv.json")
    }

    func value(_ key: String) -> JSONValue? { values[key] }

    func set(_ value: JSONValue?, for key: String) {
        values[key] = value
        scheduleSave()
    }

    var allKeys: [String] { Array(values.keys) }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: Self.saveDelayNanoseconds)
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    /// 予定している保存を今すぐ（裏へ回る前など）。
    func saveNow() {
        saveTask?.cancel()
        saveTask = nil
        guard let data = try? JSONEncoder().encode(values) else { return }
        writer.write(data, to: fileURL)
    }
}

/// ファイルを書くだけの裏の直列キュー。
final class AgendaFileWriter: @unchecked Sendable {
    private let queue = DispatchQueue(label: "PrintNote.agenda.writer")

    func write(_ data: Data, to url: URL) {
        queue.async {
            try? FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try? data.write(to: url, options: .atomic)
        }
    }
}

// MARK: - 家のサーバー（後でつなぐ）

struct AgendaServerError: LocalizedError, Equatable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }

    static let notConnected = AgendaServerError("家のサーバーにまだつないでいません。設定の「つなぐ先」でアドレスと合言葉を入れると、ここに出ます。")
}

/// 家のサーバー（PocketBase の kv・assignments と、学習マネージャーの /ai/agenda）。
/// 同期の段で本物をつなぐ。今は `OfflineAgendaRemote`（つながっていない）を使う。
protocol AgendaRemote: Sendable {
    var isConnected: Bool { get }
    /// kv の1行の data（無い・消されていれば nil）。
    func getKV(_ key: String) async throws -> JSONValue?
    func putKV(_ key: String, _ value: JSONValue) async throws
    /// assignments の行（deleted != true、新しい順）。
    func listAssignments() async throws -> [JSONValue]
    /// 予定づくりを始める（POST /ai/agenda {date, request}）。job の id を返す。
    func startAgendaJob(date: String, request: String) async throws -> String
    /// 予定づくりの進み具合（GET /ai/agenda/{job}: state・stage・partial・planReady・error）。
    func agendaJobStatus(_ job: String) async throws -> JSONValue
    /// 問題の開く・提出に使う口（行の書き換え・ファイル・採点の依頼）。つながっていなければ nil。
    var assignmentServer: (any AssignmentServer)? { get }
    /// 問題の箱（problem_box）の口。つながっていなければ nil。
    var problemBoxServer: (any ProblemBoxServer)? { get }
}

extension AgendaRemote {
    /// 既定（端末の中だけ・テストの偽物）: 問題の提出はできない。
    var assignmentServer: (any AssignmentServer)? { nil }
}

/// 家のサーバーにつながっていないとき。読み書きは端末の中だけで行う。
struct OfflineAgendaRemote: AgendaRemote {
    var isConnected: Bool { false }
    func getKV(_ key: String) async throws -> JSONValue? { throw AgendaServerError.notConnected }
    func putKV(_ key: String, _ value: JSONValue) async throws { throw AgendaServerError.notConnected }
    func listAssignments() async throws -> [JSONValue] { throw AgendaServerError.notConnected }
    func startAgendaJob(date: String, request: String) async throws -> String {
        throw AgendaServerError("自宅サーバーを設定してください")
    }
    func agendaJobStatus(_ job: String) async throws -> JSONValue { throw AgendaServerError.notConnected }
}

/// 付けた・外したの記録を、項目ごとに新しい時刻のほうで合わせる（今のアプリの AgendaService.mergeChecks）。
enum CheckMerge {
    struct Result: Equatable {
        var checked: [String: String]
        var unchecked: [String: String]
    }

    static func merge(
        localChecked: [String: String], localUnchecked: [String: String],
        remoteChecked: [String: String], remoteUnchecked: [String: String]
    ) -> Result {
        func later(_ a: String?, _ b: String?) -> String? {
            AgendaTime.ms(a) >= AgendaTime.ms(b) ? a : b
        }
        var checked: [String: String] = [:]
        var unchecked: [String: String] = [:]
        let ids = Set(localChecked.keys).union(localUnchecked.keys).union(remoteChecked.keys).union(remoteUnchecked.keys)
        for id in ids {
            let on = later(localChecked[id], remoteChecked[id])
            let off = later(localUnchecked[id], remoteUnchecked[id])
            if let off { unchecked[id] = off }
            // 付けた時刻が外した時刻より新しい（または外した記録がない）なら付いたまま。
            if let on, off == nil || AgendaTime.ms(on) > AgendaTime.ms(off) { checked[id] = on }
        }
        return Result(checked: checked, unchecked: unchecked)
    }

    static func differs(_ a: [String: String], _ b: [String: String]) -> Bool {
        a.count != b.count || a.contains { b[$0.key] != $0.value }
    }
}
