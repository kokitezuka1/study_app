import CoreGraphics
import Foundation

// 秘書の命令 figure_add: 式と点だけを受け取り、アプリの中で図を描いてページに貼る。
// 画像を base64 で送る image_add より、送る文がずっと短い（1枚でおよそ500字）。何枚でも、ノートを書くのは1回。
//
// 図1枚の書き方（figures の中身。使わない項目は省く）:
//   at     [左, 上, 幅] か [左, 上, 幅, 高さ]（ページの割合。省略は [0.1, 0.1, 0.5]）
//   id     前に貼った図・画像の id。その場所の絵を描き直す（at を省けば場所と幅はそのまま）
//   vars   式の文字の値 {"v0": 2, "g": 1}
//   axes   軸の名前 ["t", "v"]（省略は x・y。false で軸なし）。横軸の名前は、式の中の変数としても使える
//   x・y   見せる範囲 [最小, 最大]（省略は中身に合わせる）
//   xt・yt 目盛り。true で数字、[[値, "字"], ...] で決めた所だけ（省略はなし）
//   grid   true で方眼 / equal true で縦横の1を同じ長さに / size 文字の大きさの倍率 / bg 下地の色 / dark 黒い紙用
//   draw   描くもの。種類は1つにつき1つ:
//     {"f": "v0-g t", "on": [0, 4]}                      曲線。fill を付けると横軸（to の式があればその線）との間を塗る
//     {"line": [[4, 0], [4, -2]]}                        折れ線
//     {"poly": [[0, 0], [4, 0], [4, 2]], "fill": "red"}  多角形
//     {"arrow": [[0, 0], [2, 1]], "both": true}          矢印（both で両側）
//     {"circle": [0, 0, 1]} か [x, y, 半径, 角1, 角2]     円・弧（度）
//     {"dot": [2, 0], "open": true}                      点（open で白丸）
//     {"text": "傾き −g", "at": [1, 1.6], "side": "ur"}  文字。side は点のどちら側か（l r u d。省略は真ん中）
//     共通: c 線の色（"none" で線なし）・fill 塗る色・w 太さの倍率・dash true で点線。文字は s 大きさの倍率・b 太字
//   座標・範囲・値は、数でも "v0/g" のような式でもよい。

/// 文字を測る・絵にする口（テストではにせもの）。
struct SecretaryFigureEnvironment: Sendable {
    var measure: @Sendable (FigureText) -> CGSize
    var png: @Sendable (FigureDrawing) async -> Data?
}

enum SecretaryFigureActions {
    static let maxFigures = 8
    static let maxItems = 80
    static let maxPoints = 400

    static var definitions: [SecretaryActionDefinition] {
        [
            SecretaryActionDefinition(
                name: "figure_add",
                description: "式と点を送るだけで、グラフや図（v-t グラフ・放物線・力の矢印など）をアプリが描いてページに貼る。下地は透明。何枚でも1回で貼り、戻すのも1回",
                args: [
                    "note": .string(SecretaryStandardActions.noteArg, required: true),
                    "page": .any(SecretaryStandardActions.pageArg),
                    "figures": .array(
                        "図の配列（\(maxFigures)枚まで）。1枚は {at:[左,上,幅,高さ?](割合), axes:[\"t\",\"v\"]|false, vars:{v0:2,g:1}, x:[最小,最大], y:[..], xt/yt:true|[[値,\"字\"]], grid, equal, size, bg, dark, id:描き直す図, draw:[..]}。"
                            + "draw は {f:\"v0-g t\",on:[0,4],to:\"式\"}・{line:[[x,y],..]}・{poly:[..]}・{arrow:[[x,y],[x,y]],both}・{circle:[x,y,半径,角1?,角2?]}・{dot:[x,y],open}・{text:\"v₀\",at:[x,y],side:\"l|r|u|d|ur\",s,b}。"
                            + "共通 c:色 fill:塗る色 w:太さ dash。色は \(FigureColor.names.map(\.0).joined(separator: " ")) #RRGGBB none。座標は \"v0/g\" のような式でもよい",
                        required: true),
                ],
                confirmTitle: "図を描いて貼る"),
        ]
    }

    @MainActor
    static func handlers(_ environment: SecretaryFigureEnvironment) -> [String: SecretaryActionHandler] {
        ["figure_add": { c, a in
            let doc = try c.doc(a.secString("note"))
            let target = try SecretaryStandardActions.resolvePage(doc, a["page"])
            let directory = try c.resources.requireImageDirectory()
            let page = target.page
            let list = a["figures"]?.array ?? []
            if list.isEmpty { throw SecretaryActionError("図（figures）がありません") }
            if list.count > maxFigures { throw SecretaryActionError("図は1回に \(maxFigures) 枚までです（\(list.count) 枚）") }
            var jobs: [Job] = []
            for (i, raw) in list.enumerated() {
                do {
                    let job = try makeJob(raw, page: page, newID: c.newID(), measure: environment.measure)
                    if jobs.contains(where: { $0.id == job.id }) { throw FigureError("同じ図（\(job.id)）を2回描き直そうとしています") }
                    jobs.append(job)
                } catch let e as FigureError {
                    throw SecretaryActionError("図 \(i + 1): \(e.message)")
                }
            }
            let ready = jobs
            let redrawn = ready.filter(\.replaces).count
            let what = redrawn == ready.count ? "図を \(redrawn) 枚描き直します"
                : redrawn == 0 ? "図を \(ready.count) 枚描いて貼ります" : "図を \(ready.count - redrawn) 枚貼り、\(redrawn) 枚描き直します"
            return SecretaryActionPlan(
                capture: ready.map { SecretaryMoreActions.itemCapture(doc.id, page.id, "imageNotes", $0.id) },
                detail: "「\(doc.title)」の \(target.index + 1) ページ目に、\(what)"
            ) {
                var result: SecretaryObject = [
                    "page": .string(page.id),
                    "figures": .array(ready.map { ["id": .string($0.id), "ratio": SecretaryActionSupport.ratioJSON($0.rect, page: page)] }),
                ]
                let present = Set(c.repo.note(id: doc.id)?.pages.first { $0.id == page.id }?.imageNotes.map(\.id) ?? [])
                if redrawn == 0, ready.allSatisfy({ present.contains($0.id) }) {
                    return SecretaryActionOutcome("すでに貼ってあります", data: result)
                }
                var keys: [String: String] = [:]
                for (i, job) in ready.enumerated() {
                    c.progress("図を描いています \(i + 1)/\(ready.count)", done: i, total: ready.count)
                    guard let data = await environment.png(job.drawing),
                          let image = await Task.detached(operation: { ImageStore.importImage(data, into: directory) }).value else {
                        throw SecretaryActionError("図 \(i + 1) を絵にできませんでした")
                    }
                    keys[job.id] = image.key
                }
                // ノートを書くのは、全部描いてから1回だけ。
                try SecretaryMoreActions.editPage(c, doc.id, page.id) { p in
                    for job in ready {
                        guard let key = keys[job.id] else { continue }
                        if let i = p.imageNotes.firstIndex(where: { $0.id == job.id }) {
                            p.imageNotes[i].imageKey = key
                            p.imageNotes[i].rect = job.rect
                        } else if job.replaces {
                            throw SecretaryActionError("画像が見つかりません: \(job.id)")
                        } else {
                            p.imageNotes.append(ImageNote(id: job.id, rect: job.rect, imageKey: key))
                        }
                    }
                }
                result["redrawn"] = .number(Double(redrawn))
                return SecretaryActionOutcome(redrawn == ready.count ? "図を \(redrawn) 枚描き直しました"
                    : redrawn == 0 ? "図を \(ready.count) 枚貼りました" : "図を \(ready.count - redrawn) 枚貼り、\(redrawn) 枚描き直しました", data: result)
            }
        }]
    }

    // MARK: 図1枚の下ごしらえ

    struct Job: Sendable {
        var id: String
        var replaces: Bool
        /// ページの画像座標での置き場所。
        var rect: CGRect
        var drawing: FigureDrawing
    }

    /// 図を読んで、置き場所まで決める（書き方の間違いは、何も変えないうちに断る）。
    static func makeJob(_ raw: SecretaryJSON, page: StudyPage, newID: String, measure: @escaping (FigureText) -> CGSize) throws -> Job {
        guard let o = raw.object else { throw FigureError("{at, axes, draw} の形にしてください") }
        let W = Double(page.imageWidth), H = Double(page.imageHeight)
        guard W > 0, H > 0 else { throw FigureError("ページの大きさが分かりません") }
        var old: ImageNote?
        if let id = o["id"]?.string, !id.isEmpty {
            old = page.imageNotes.first { $0.id == id }
            if old == nil { throw FigureError("このページに、描き直す図がありません: \(id)") }
        }

        var place = [0.1, 0.1, 0.5]
        if let at = o["at"], !at.isNull {
            place = (at.array ?? []).compactMap(\.number)
            guard place.count == at.array?.count, (3...4).contains(place.count), place.allSatisfy({ (0...1).contains($0) }), place[2] >= 0.05 else {
                throw FigureError("at は [左, 上, 幅] か [左, 上, 幅, 高さ] を 0〜1 の割合で書いてください")
            }
        } else if let old {
            place = [Double(old.rect.minX) / W, Double(old.rect.minY) / H, Double(old.rect.width) / W]
        }
        let unit = W / FigureLayout.pageUnits
        let drawing = try FigureLayout.drawing(figure(o), width: place[2] * W / unit,
                                               height: place.count > 3 ? place[3] * H / unit : nil, measure: measure)
        let size = CGSize(width: Double(drawing.size.width) * unit, height: Double(drawing.size.height) * unit)
        guard Double(size.height) <= H else { throw FigureError("図がページより縦に長くなります（幅を小さくするか、高さを書いてください）") }
        // 新しい図は、はみ出さない所まで戻す。描き直す図は、at が無ければ動かさない。
        var origin = CGPoint(x: place[0] * W, y: place[1] * H)
        if old == nil || o["at"]?.array != nil {
            origin = CGPoint(x: min(Double(origin.x), W - Double(size.width)), y: min(Double(origin.y), H - Double(size.height)))
        }
        return Job(id: old?.id ?? newID, replaces: old != nil, rect: CGRect(origin: origin, size: size), drawing: drawing)
    }

    // MARK: 書き方 → 図

    static func figure(_ o: SecretaryObject) throws -> Figure {
        try checkKeys(o, ["at", "id", "vars", "axes", "x", "y", "xt", "yt", "grid", "equal", "size", "bg", "dark", "draw"], "図")
        var figure = Figure()
        var names = FigureNames()
        if let vars = o["vars"], !vars.isNull {
            guard let table = vars.object else { throw FigureError("vars は {\"v0\": 2} の形にしてください") }
            names = try FigureNames(table.mapValues { try number($0, FigureNames(), "vars の値") })
        }
        if let axes = o["axes"], !axes.isNull {
            if axes.bool == false {
                figure.axisNames = nil
            } else if axes.bool != true {
                guard let list = axes.array, list.count == 2, list.allSatisfy({ $0.string != nil }) else {
                    throw FigureError("axes は [\"t\", \"v\"] か false にしてください")
                }
                figure.axisNames = list.compactMap(\.string)
                let variable = FigureNames.clean(list[0].trimmedString)
                if let first = variable.first, first.isLetter, variable.allSatisfy({ $0.isLetter || $0.isNumber }) { names.variable = variable }
            }
        }
        figure.xRange = try range(o["x"], names, "x")
        figure.yRange = try range(o["y"], names, "y")
        figure.xTicks = try ticks(o["xt"], names, "xt")
        figure.yTicks = try ticks(o["yt"], names, "yt")
        figure.grid = try flag(o, "grid")
        figure.equal = try flag(o, "equal")
        figure.dark = try flag(o, "dark")
        figure.textScale = min(max(try o["size"].map { try number($0, names, "size") } ?? 1, 0.4), 4)
        figure.background = try color(o["bg"], "bg")

        guard let draw = o["draw"]?.array, !draw.isEmpty else { throw FigureError("描くもの（draw）がありません") }
        if draw.count > maxItems { throw FigureError("draw は \(maxItems) 個までです（\(draw.count) 個）") }
        for (i, raw) in draw.enumerated() {
            do {
                figure.elements.append(try element(raw, names))
            } catch let e as FigureError {
                throw FigureError("draw の \(i + 1) 番目: \(e.message)")
            }
        }
        // 円は、指定がなくても丸く描く。
        if o["equal"] == nil, figure.elements.contains(where: { if case .circle = $0.shape { true } else { false } }) { figure.equal = true }
        return figure
    }

    private static let kinds = ["f", "line", "poly", "arrow", "circle", "dot", "text"]

    private static func element(_ raw: SecretaryJSON, _ names: FigureNames) throws -> Figure.Element {
        guard let o = raw.object else { throw FigureError("{\"f\": \"2-x\"} のような形にしてください") }
        let found = kinds.filter { o[$0] != nil }
        guard found.count == 1, let kind = found.first, let body = o[kind] else {
            throw FigureError("種類は \(kinds.joined(separator: " ")) のどれか1つを書いてください")
        }
        let common = ["c", "fill", "w", "dash"]
        let extra = ["f": ["on", "to"], "arrow": ["both"], "dot": ["open"], "text": ["at", "side", "s", "b"]]
        try checkKeys(o, [kind] + common + (extra[kind] ?? []), kind)

        let shape: Figure.Shape
        switch kind {
        case "f":
            guard let text = body.string ?? body.number.map({ FunctionGraph.plain($0) }) else { throw FigureError("f は式の文字にしてください") }
            let on = try range(o["on"], names, "on")
            let base = try o["to"].map { to -> FunctionExpression in
                guard let text = to.string ?? to.number.map({ FunctionGraph.plain($0) }) else { throw FigureError("to は式の文字にしてください") }
                return try names.formula(text)
            }
            shape = .curve(try names.formula(text), from: on?.lowerBound, to: on?.upperBound, base: base)
        case "line", "poly":
            let list = try points(body, names, kind)
            guard list.count >= (kind == "line" ? 2 : 3) else { throw FigureError("\(kind) の点が足りません") }
            shape = .path(list, closed: kind == "poly")
        case "arrow":
            let list = try points(body, names, kind)
            guard list.count == 2 else { throw FigureError("arrow は [[x, y], [x, y]] の2点にしてください") }
            shape = .arrow(list[0], list[1], both: try flag(o, "both"))
        case "circle":
            let v = try numbers(body, names, kind)
            guard v.count == 3 || v.count == 5, v[2] > 0 else { throw FigureError("circle は [x, y, 半径] か [x, y, 半径, 角1, 角2] にしてください") }
            shape = .circle(CGPoint(x: v[0], y: v[1]), radius: v[2], from: v.count > 3 ? v[3] : 0, to: v.count > 3 ? v[4] : 360)
        case "dot":
            shape = .dot(try point(body, names, kind), open: try flag(o, "open"))
        default:
            guard let text = body.string, !text.isEmpty, text.count <= 80 else { throw FigureError("text は80字までの文字にしてください") }
            guard let at = o["at"] else { throw FigureError("text には置く所（at: [x, y]）が要ります") }
            shape = .text(text, at: try point(at, names, "at"), side: try FigureSide(o["side"]?.string ?? ""),
                          scale: min(max(try o["s"].map { try number($0, names, "s") } ?? 1, 0.3), 5), bold: try flag(o, "b"))
        }

        let fill = try color(o["fill"], "fill")
        var line = try color(o["c"], "c")
        // 線の色を書かなければ黒。塗るだけの形（fill だけ）は線なし。
        if o["c"] == nil, fill == nil { line = .ink }
        return Figure.Element(shape: shape, color: line, fill: fill,
                              width: min(max(try o["w"].map { try number($0, names, "w") } ?? 1, 0.2), 8), dash: try flag(o, "dash"))
    }

    // MARK: 値の読み方

    private static func checkKeys(_ o: SecretaryObject, _ allowed: [String], _ what: String) throws {
        let unknown = o.keys.filter { !allowed.contains($0) }.sorted()
        if let first = unknown.first { throw FigureError("\(what)に「\(first)」は使えません（使えるのは \(allowed.joined(separator: " "))）") }
    }

    private static func flag(_ o: SecretaryObject, _ key: String) throws -> Bool {
        guard let v = o[key], !v.isNull else { return false }
        guard let b = v.bool else { throw FigureError("\(key) は true / false にしてください") }
        return b
    }

    private static func color(_ v: SecretaryJSON?, _ key: String) throws -> FigureColor? {
        guard let v, !v.isNull else { return nil }
        guard let text = v.string else { throw FigureError("\(key) は色の名前にしてください") }
        return text == "none" ? nil : try FigureColor(text)
    }

    /// 数か、数になる式（"v0/g"）。
    private static func number(_ v: SecretaryJSON, _ names: FigureNames, _ what: String) throws -> Double {
        if let n = v.number, n.isFinite { return n }
        if let text = v.string { return try names.value(text) }
        throw FigureError("\(what) は数か式にしてください")
    }

    private static func numbers(_ v: SecretaryJSON, _ names: FigureNames, _ what: String) throws -> [Double] {
        guard let list = v.array else { throw FigureError("\(what) は [ ] の並びにしてください") }
        return try list.map { try number($0, names, what) }
    }

    private static func point(_ v: SecretaryJSON, _ names: FigureNames, _ what: String) throws -> CGPoint {
        let pair = try numbers(v, names, what)
        guard pair.count == 2 else { throw FigureError("\(what) の点は [x, y] にしてください") }
        return CGPoint(x: pair[0], y: pair[1])
    }

    private static func points(_ v: SecretaryJSON, _ names: FigureNames, _ what: String) throws -> [CGPoint] {
        guard let list = v.array else { throw FigureError("\(what) は [[x, y], ...] にしてください") }
        if list.count > maxPoints { throw FigureError("\(what) の点は \(maxPoints) 個までです") }
        return try list.map { try point($0, names, what) }
    }

    private static func range(_ v: SecretaryJSON?, _ names: FigureNames, _ what: String) throws -> ClosedRange<Double>? {
        guard let v, !v.isNull else { return nil }
        let pair = try numbers(v, names, what)
        guard pair.count == 2, pair[0] < pair[1] else { throw FigureError("\(what) は [小さい数, 大きい数] にしてください") }
        return pair[0]...pair[1]
    }

    private static func ticks(_ v: SecretaryJSON?, _ names: FigureNames, _ what: String) throws -> Figure.Ticks {
        guard let v, !v.isNull else { return .none }
        if let on = v.bool { return on ? .auto : .none }
        guard let list = v.array, list.count <= 60 else { throw FigureError("\(what) は true か [[値, \"字\"], ...] にしてください") }
        return .list(try list.map { item in
            guard let pair = item.array else {
                let n = try number(item, names, what)
                return Figure.Tick(value: n, label: item.string ?? FunctionGraph.plain(n).replacingOccurrences(of: "-", with: "−"))
            }
            guard pair.count == 2, let label = pair[1].string else { throw FigureError("\(what) は [値, \"字\"] の形にしてください") }
            return Figure.Tick(value: try number(pair[0], names, what), label: label)
        })
    }
}
