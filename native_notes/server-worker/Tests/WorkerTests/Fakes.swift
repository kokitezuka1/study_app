import CoreShims
import Foundation
import XCTest
@testable import PrintNoteNotes

/// メモリの中の同期サーバー（行は丸ごと差し替え。PocketBase と同じく、読んでから書くまでを守る仕組みは無い）。
actor FakeServer: HomeSyncAPI {
    private var rows: [String: [String: JSONObject]] = [:]
    private var files: [String: Data] = [:]
    private var seq = 0
    private(set) var offline = false
    /// ページ・ノートへの書き込み（"device:page_id" / "device:note"）。
    private(set) var writes: [String] = []
    /// 書き込みの直前に1回だけ起こすこと（ほかの端末の書き込みを割り込ませる）。
    private var interrupt: (collection: String, device: String, body: @Sendable () async -> Void)?

    func setOffline(_ value: Bool) { offline = value }
    func clearWrites() { writes = [] }
    func beforeNextWrite(to collection: String, by device: String, _ body: @escaping @Sendable () async -> Void) {
        interrupt = (collection, device, body)
    }

    private func check() throws { if offline { throw HomeSyncError.unreachable("テスト") } }
    private func stamp() -> String {
        seq += 1
        return "2026-12-28 00:00:00." + String(repeating: "0", count: max(0, 7 - String(seq).count)) + "\(seq)Z"
    }

    func row(_ collection: String, _ id: String) -> JSONObject? { rows[collection]?[id] }
    func all(_ collection: String) -> [JSONObject] { sorted(collection) }
    func put(_ collection: String, _ id: String, _ row: JSONObject) {
        var r = row
        r["id"] = .string(id)
        r["updated"] = .string(stamp())
        rows[collection, default: [:]][id] = r
    }
    func kv(_ key: String) -> JSONValue? { rows["kv"]?[HomeSyncRecordID.kv(key)]?["data"] }
    func putKv(_ key: String, _ value: JSONValue) { put("kv", HomeSyncRecordID.kv(key), ["key": .string(key), "data": value, "deleted": .bool(false)]) }
    func file(_ key: String) -> Data? { files[key] }
    func keys() -> [String] { files.keys.sorted() }
    func putFile(_ key: String, _ data: Data) {
        files[key] = data
        put("blobs", HomeSyncRecordID.blob(key), ["key": .string(key), "file": .string("f.bin")])
    }

    func get(_ collection: String, _ id: String) async throws -> JSONObject? {
        try check()
        return rows[collection]?[id]
    }

    func upsert(_ collection: String, _ id: String, _ data: JSONObject) async throws {
        try check()
        let device = SyncJSON.string(data["device"]) ?? ""
        if let i = interrupt, i.collection == collection, i.device == device {
            interrupt = nil
            await i.body()
        }
        try check()
        var r = rows[collection]?[id] ?? [:]
        for (k, v) in data { r[k] = v }
        put(collection, id, r)
        if collection != "kv" { writes.append("\(device):\(SyncJSON.string(data["page_id"]) ?? "note")") }
    }

    func delete(_ collection: String, _ id: String) async throws {
        try check()
        rows[collection]?[id] = nil
    }

    private func sorted(_ collection: String) -> [JSONObject] {
        (rows[collection] ?? [:]).values.sorted { (SyncJSON.string($0["updated"]) ?? "") < (SyncJSON.string($1["updated"]) ?? "") }
    }

    func listSince(_ collection: String, since: String, sinceId: String, perPage: Int) async throws -> [JSONObject] {
        try check()
        return Array(sorted(collection).filter { since.isEmpty || (SyncJSON.string($0["updated"]) ?? "") > since }.prefix(perPage))
    }

    func list(_ collection: String, filter: String, sort: String, limit: Int) async throws -> [JSONObject] {
        try check()
        var out = sorted(collection)
        if filter.hasPrefix("note_id = \"") {
            let id = String(filter.dropFirst(11).dropLast())
            out = out.filter { SyncJSON.string($0["note_id"]) == id }
        }
        return Array((sort.hasPrefix("-") ? out.reversed() : out).prefix(limit))
    }

    func listIds(_ collection: String) async throws -> Set<String> { Set((rows[collection] ?? [:]).keys) }
    func uploadBlob(_ key: String, _ data: Data) async throws {
        try check()
        if files[key] == nil { putFile(key, data) }
    }
    func downloadBlob(_ key: String) async throws -> Data? {
        try check()
        return files[key]
    }
    func blobFilePaths(_ keys: [String]) async throws -> [String: String] {
        Dictionary(uniqueKeysWithValues: keys.filter { files[$0] != nil }.map { ($0, "/api/files/blobs/\(HomeSyncRecordID.blob($0))/f.bin") })
    }
    func deleteBlob(_ key: String) async throws {
        files[key] = nil
        rows["blobs"]?[HomeSyncRecordID.blob(key)] = nil
    }
}

/// iPad のかわり。同期はアプリの HomeSyncEngine そのもの。本人の書き込みは、アプリの画面と同じく版なしで保存する。
@MainActor
final class Tablet {
    let engine: HomeSyncEngine
    let local: FileHomeSyncLocal
    let clock: Clock
    /// ノートを開いたままの画面。自分の版を持ち続けて丸ごと保存し、`reload` した時だけ読み直して、同期に知らせる
    /// （12/28 に直したアプリ）。false なら、直す前のアプリ（読み直しても知らせない）。
    let hasOpenScreen: Bool
    private let counter = OpenNoteCounter()
    private var tokens: [OpenNoteCounter.Token] = []
    private var screens: [String: StudyDocument] = [:]

    init(_ server: FakeServer, folder: URL, name: String, clock: Clock, hasOpenScreen: Bool = false) {
        self.clock = clock
        self.hasOpenScreen = hasOpenScreen
        let counter = self.counter
        let notes = folder.appendingPathComponent("notes")
        local = FileHomeSyncLocal(notesDirectory: notes, imagesDirectory: notes.appendingPathComponent("images"))
        engine = HomeSyncEngine(api: server, local: local, state: MemoryHomeSyncState(),
                                clock: HybridLogicalClock(device: name, now: { clock.millis }), device: name, automatic: false,
                                isNoteOpen: { counter.isOpen($0) }, now: { clock.date })
    }

    /// 本人が書く（つながっていなくても、手元には残る）。
    func write(_ id: String, _ change: (inout StudyDocument) -> Void) async {
        if hasOpenScreen {
            if screens[id] == nil {
                tokens.append(counter.open(id))
                await engine.noteOpened(id)
                await reload(id)
            }
            guard var document = screens[id] else { return }
            change(&document)
            document.updatedAt = clock.date
            screens[id] = document
            try? DocumentStore.encodeAndWrite(document, to: url(id))
            await engine.schedulePush(id)
            await engine.stampLocal(id) // 1.2秒後の送信が、つながっていなくても版を付ける
            return
        }
        _ = local.updateDocument(id) { json in
            guard let json, var document = try? NoteJSON.decoder().decode(StudyDocument.self, from: SyncJSON.encode(json)) else { return nil }
            change(&document)
            document.updatedAt = self.clock.date
            return try? ServerNoteRepository.json(document)
        }
        await engine.schedulePush(id)
    }

    private func url(_ id: String) -> URL { local.notesDirectory.appendingPathComponent("\(id).json") }

    /// 画面がファイルを読み直す（届いてから少し後。NoteEditorViewController.reloadAfterOutsideChange と同じ順）。
    func reload(_ id: String) async {
        guard hasOpenScreen else { return }
        let url = url(id)
        let stamp = NoteFileCoordinator.shared.withLock(url) { () -> String? in
            screens[id] = (try? NoteFileCoordinator.shared.readDocument(url)) ?? nil
            return NoteFileCoordinator.stamp(of: url)?.text
        }
        await engine.noteReloaded(id, stamp: stamp ?? "")
    }

    func sync() async {
        await engine.flushPushes()
        await engine.pullNow()
        await engine.flushPushes()
    }

    func document(_ id: String) -> StudyDocument? {
        local.document(id).flatMap { try? NoteJSON.decoder().decode(StudyDocument.self, from: SyncJSON.encode($0)) }
    }
}

final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var ms: Int64 = 1_798_000_000_000
    var millis: Int64 { lock.withLock { ms } }
    var date: Date { Date(timeIntervalSince1970: Double(millis) / 1000) }
    func advance(_ seconds: Double) { lock.withLock { ms += Int64(seconds * 1000) } }
}

struct Seeded: RandomNumberGenerator {
    var s: UInt64
    mutating func next() -> UInt64 {
        s &+= 0x9E37_79B9_7F4A_7C15
        var z = s
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

func stroke(_ id: String, _ x: Double = 10) -> Stroke {
    Stroke(id: id, color: 0xFF000000, width: 3, isMarker: false, points: [CGPoint(x: x, y: 10), CGPoint(x: x + 5.25, y: 20)], pressures: [0.5, 0.6])
}

func page(_ id: String, _ strokes: [Stroke] = []) -> StudyPage {
    var p = StudyPage.blank(id: id)
    p.strokes = strokes
    return p
}
