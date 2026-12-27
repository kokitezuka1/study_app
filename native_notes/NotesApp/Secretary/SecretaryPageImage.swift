import CoreGraphics
import Foundation

// 秘書の命令「今開いている画面を読む」（screen_read）と「ページを見たままの絵で受け取る」（page_image）。
//
// - どちらも読むだけ（ノート・手書きは変えない。保存の予定を先に書くだけ）。端末ごとのものなので device の指定が要る。
// - 絵は、結果の文字（kv）には入れない。kv はほかの端末にも配られ、秘書の側で長い文字は切られるため。
//   家のサーバーのファイル置き場（blobs）に置き、結果にはそのキーだけを書く。受け取った側が、読んだら消す。
// - 受け取られなくても残らないよう、この端末も `keepSeconds` 後（アプリが裏へ回ったら少し後）に消す。
//   消せなかったキーは覚えておき、次に使うときに消す（SecretaryPageImageShelf）。
// 絵を描く所と、アプリの画面・同期につなぐ所は SecretaryPageImageRenderer.swift（UIKit が要る）。

/// いま前に出ているウインドウで開いているノートとページ。
struct SecretaryOpenPage {
    /// 編集画面の今の中身（まだファイルに書いていない線も入る）。
    var document: StudyDocument
    /// 一番広く見えているページ（0から）。
    var pageIndex: Int
    /// 中身を見せている付箋（めくってある付箋）。
    var revealedStickers: Set<String> = []

    /// ページの位置（ページが減っていても、範囲の外を指さない）。
    var clampedIndex: Int? {
        document.pages.isEmpty ? nil : min(max(pageIndex, 0), document.pages.count - 1)
    }
}

/// 描いてほしいページ。
struct SecretaryPageImageRequest: Sendable {
    var noteID: String
    var page: StudyPage
    var revealedStickers: Set<String> = []
    /// 全体の絵のうち、この枠だけを大きく描く（割合 0〜1）。nil なら全体。
    var crop: CGRect?
}

/// 描けた絵。
struct SecretaryPageImage: Equatable, Sendable {
    var jpeg: Data
    var width: Int
    var height: Int
    /// 背景（プリント・PDF）があるはずのページなのに、この端末にまだ無くて描けなかった。
    var backgroundMissing = false
}

/// この2つの命令がアプリに頼むこと（テストでは、にせのものを渡す）。
@MainActor
struct SecretaryPageImageEnvironment {
    /// いま開いているノートとページ（ノートを開いていなければ nil）。
    var openPage: @MainActor () -> SecretaryOpenPage?
    /// ロックされていて、まだ解除していないノートか。
    var isLocked: @MainActor (String) -> Bool
    /// ページを絵にする（重いので裏で描く）。描けなければ nil。
    var render: @MainActor (SecretaryPageImageRequest) async -> SecretaryPageImage?
    /// 絵の置き場所。
    var shelf: SecretaryPageImageShelf
}

/// 絵を短い間だけ家のサーバーに置く棚。置いたキーを覚えておき、時間が来たら必ず消す。
@MainActor
final class SecretaryPageImageShelf {
    /// 置いておく時間（秒）。
    nonisolated static let keepSeconds: TimeInterval = 5 * 60
    /// blobs のキーの頭（サーバー側の片付けも、この頭で見分ける）。
    nonisolated static let keyPrefix = "duet-page/"
    nonisolated static let defaultsKey = "secretary.pageImages.pending"

    /// 置く（置けたら true）。
    private let upload: @MainActor (String, Data) async -> Bool
    /// 消す（消せた・もう無い なら true）。
    private let remove: @MainActor (String) async -> Bool
    private let defaults: UserDefaults
    private let clock: () -> Date
    private let schedulesSweep: Bool
    /// 絵を置いた時に呼ぶ（アプリは、裏へ回った時に消す用意をする）。
    var onPut: (@MainActor () -> Void)?

    init(defaults: UserDefaults = .standard, clock: @escaping () -> Date = Date.init, schedulesSweep: Bool = true,
         upload: @escaping @MainActor (String, Data) async -> Bool,
         remove: @escaping @MainActor (String) async -> Bool) {
        self.defaults = defaults
        self.clock = clock
        self.schedulesSweep = schedulesSweep
        self.upload = upload
        self.remove = remove
    }

    /// まだ消していないキーと、消す時刻（エポック秒）。
    var pending: [String: Double] {
        defaults.dictionary(forKey: Self.defaultsKey) as? [String: Double] ?? [:]
    }

    private func setPending(_ key: String, _ until: Double?) {
        var all = pending
        all[key] = until
        if all.isEmpty { defaults.removeObject(forKey: Self.defaultsKey) } else { defaults.set(all, forKey: Self.defaultsKey) }
    }

    /// 絵を置いて、キーと消す時刻を返す。置けなければ例外。
    func put(_ jpeg: Data) async throws -> (key: String, until: Date) {
        await sweep()
        // 当てられない名前にする（命令の id だけだと、時刻から想像できる）。
        let key = "\(Self.keyPrefix)\(UUID().uuidString.lowercased()).jpg"
        let until = clock().addingTimeInterval(Self.keepSeconds)
        // 送る前に覚える（送り終わる前にアプリが止まっても、次に消せるように）。
        setPending(key, until.timeIntervalSince1970)
        guard await upload(key, jpeg) else {
            // 返事だけ届かず、サーバーには置けていることもあるので、消す頼みも出しておく。
            if await remove(key) { setPending(key, nil) }
            throw SecretaryActionError("ページの絵を家のサーバーに送れませんでした（同期がつながっているか確かめてください）")
        }
        onPut?()
        if schedulesSweep {
            Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64((Self.keepSeconds + 1) * 1_000_000_000))
                await self?.sweep()
            }
        }
        return (key, until)
    }

    /// 時間の来た絵を消す（`all` なら全部）。消せなかったものは覚えたままにして、次に消す。
    func sweep(all: Bool = false) async {
        let now = clock().timeIntervalSince1970
        for (key, until) in pending where all || until <= now {
            if await remove(key) { setPending(key, nil) }
        }
    }
}

enum SecretaryPageImageActions {
    private static let ratioNote = "全体の絵に対する割合 0〜1"

    static var definitions: [SecretaryActionDefinition] {
        [
            SecretaryActionDefinition(
                name: "screen_read",
                description: "この端末で今開いているノートとページ（題・id・何ページ目か）。ノートを開いていなければ open が false",
                args: [:], readOnly: true, needsDevice: true),
            SecretaryActionDefinition(
                name: "page_image",
                description: "ページ1枚を見たままの絵（プリント・手書き・蛍光ペン・貼った画像・文字・付箋を重ねた JPEG）で受け取る。"
                    + "省略なら今開いているページ。小さい字は x・y・width・height で一部を大きくできる",
                args: [
                    "note": .string("ノートの id（省略なら今開いているノート）"),
                    "page": .any("ページの id か、1から数えた番号（省略なら今開いているページ。開いていないノートなら先頭）"),
                    "x": .number("大きくする所の左（\(ratioNote)）"),
                    "y": .number("大きくする所の上（\(ratioNote)）"),
                    "width": .number("大きくする所の幅（\(ratioNote)）"),
                    "height": .number("大きくする所の高さ（\(ratioNote)）"),
                ], readOnly: true, needsDevice: true),
        ]
    }

    @MainActor
    static func handlers(_ environment: SecretaryPageImageEnvironment) -> [String: SecretaryActionHandler] {
        var table: [String: SecretaryActionHandler] = [:]

        table["screen_read"] = { _, _ in
            guard let open = environment.openPage() else {
                return .read(SecretaryActionOutcome("ノートは開いていません", data: ["open": false]))
            }
            let doc = open.document
            if environment.isLocked(doc.id) { throw SecretaryActionError("ロックしたノートなので読めません") }
            var data = pageData(doc, index: open.clampedIndex)
            data["open"] = true
            data["folder"] = .string(doc.group)
            data["subject"] = .string(doc.subject)
            let place = open.clampedIndex.map { "の \($0 + 1) / \(doc.pages.count) ページ目" } ?? "（ページなし）"
            return .read(SecretaryActionOutcome("「\(title(doc))」\(place)を開いています", data: data))
        }

        table["page_image"] = { c, a in
            let crop = try cropRect(a)
            let target = try resolveTarget(c, a, environment)
            let doc = target.document
            if environment.isLocked(doc.id) { throw SecretaryActionError("ロックしたノートなので読めません") }
            let page = doc.pages[target.index]
            let request = SecretaryPageImageRequest(noteID: doc.id, page: page,
                                                    revealedStickers: target.revealed, crop: crop)
            return SecretaryActionPlan {
                guard let image = await environment.render(request) else {
                    throw SecretaryActionError("ページの絵を作れませんでした")
                }
                let placed = try await environment.shelf.put(image.jpeg)
                var data = pageData(doc, index: target.index)
                data["image"] = [
                    "blob": .string(placed.key), "mediaType": "image/jpeg",
                    "width": .number(Double(image.width)), "height": .number(Double(image.height)),
                    "bytes": .number(Double(image.jpeg.count)), "until": .string(SecretaryTime.jstISO(placed.until)),
                ]
                var summary = "「\(title(doc))」の \(target.index + 1) / \(doc.pages.count) ページ目の絵"
                if crop != nil { summary += "（一部を大きくしたもの）" }
                let hidden = page.visibleForRendering.stickers.filter { !target.revealed.contains($0.id) }.count
                if hidden > 0 {
                    data["hiddenStickers"] = .number(Double(hidden))
                    summary += "（付箋で隠れている所が \(hidden) か所）"
                }
                if image.backgroundMissing {
                    data["backgroundMissing"] = true
                    summary += "（注意: プリントの背景がこの端末にまだ無く、書いたものだけの絵です）"
                }
                return SecretaryActionOutcome(summary, data: data)
            }
        }

        return table
    }

    private static func title(_ doc: StudyDocument) -> String {
        doc.title.isEmpty ? "無題のノート" : doc.title
    }

    /// ノートとページの、どちらの命令にも書く項目。`page` はページの id、`index` は1から数えた番号。
    private static func pageData(_ doc: StudyDocument, index: Int?) -> SecretaryObject {
        var data: SecretaryObject = [
            "note": .string(doc.id), "title": .string(title(doc)), "pages": .number(Double(doc.pages.count)),
        ]
        if let index {
            data["page"] = .string(doc.pages[index].id)
            data["index"] = .number(Double(index + 1))
        }
        return data
    }

    /// どのページか。開いているノートは、編集画面の今の中身を使う（ファイルより新しいことがある）。
    @MainActor
    private static func resolveTarget(_ c: SecretaryActionContext, _ a: SecretaryObject,
                                      _ environment: SecretaryPageImageEnvironment) throws
        -> (document: StudyDocument, index: Int, revealed: Set<String>) {
        let noteID = SecretaryActionSupport.trimmed(a, "note") ?? ""
        let open = environment.openPage()
        let ref = a["page"].flatMap { $0.isNull ? nil : $0 }
        if let open, noteID.isEmpty || noteID == open.document.id {
            guard let current = open.clampedIndex else { throw SecretaryActionError("ページがありません") }
            let index = try ref.map { try SecretaryStandardActions.resolvePage(open.document, $0).index } ?? current
            return (open.document, index, open.revealedStickers)
        }
        guard !noteID.isEmpty else {
            throw SecretaryActionError("ノートを開いていません（note でノートを指定するか、アプリでノートを開いてください）")
        }
        let doc = try c.doc(noteID)
        return (doc, try SecretaryStandardActions.resolvePage(doc, ref).index, [])
    }

    /// 大きくする枠（割合）。どれも省略なら nil（全体）。小さすぎる枠・はみ出す枠は、絵の中に収める。
    static func cropRect(_ a: SecretaryObject) throws -> CGRect? {
        let x = a.secNumber("x"), y = a.secNumber("y"), w = a.secNumber("width"), h = a.secNumber("height")
        if x == nil, y == nil, w == nil, h == nil { return nil }
        for value in [x, y, w, h].compactMap({ $0 }) where !(0...1).contains(value) {
            throw SecretaryActionError("x・y・width・height は 0〜1 の割合にしてください")
        }
        let left = min(x ?? 0, 0.95), top = min(y ?? 0, 0.95)
        let width = min(max(w ?? 1 - left, 0.05), 1 - left)
        let height = min(max(h ?? 1 - top, 0.05), 1 - top)
        return CGRect(x: left, y: top, width: width, height: height)
    }
}
