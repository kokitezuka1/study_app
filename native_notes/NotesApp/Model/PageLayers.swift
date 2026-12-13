import CoreGraphics
import Foundation

// ページのレイヤー（層ごとに表示・ロック）。
//
// 1) 今のアプリ（models.dart の PageLayer・PageLayerSettings）と同じ、中身の種類ごとの5つの層:
//    元ページ（background）・手書き（handwriting）・配置画像（images）・テキスト（text）・付箋と質問（studyMarks）。
//    ページの `layers` に {"visible": {名前: bool}, "locked": {名前: bool}} の形で持つ（今のアプリと同じ）。
//    既定は全部表示、元ページだけロック（今のアプリと同じ）。
// 2) このアプリで足した、手書きのレイヤー（足す・消す・並べ替える・表示・ロック・書くレイヤーを選ぶ）。
//    同じ `layers` の中に "ink": [{id, name, visible, locked}]（下から上の順）と "active": id を足す。
//    線は今までどおりページの `strokes` に入れたまま、線ごとに "ly"（レイヤーの id）を持たせる。
//    いちばん下の決まったレイヤー（id "base"）の線には "ly" を書かない（レイヤーを使わないノートは形が変わらない）。
//    今のアプリでこのノートを開いて保存すると、"ink"・"active"・"ly" は消え、線は全部1つのレイヤーに戻る
//    （線そのものは消えない）。

/// 今のアプリの5つの層（保存の名前は今のアプリの enum の名前と同じ）。
enum PageContentLayer: String, CaseIterable, Sendable {
    case background, handwriting, images, text, studyMarks

    /// 今のアプリのシートと同じ名前。
    var title: String {
        switch self {
        case .background: "元ページ"
        case .images: "配置画像"
        case .handwriting: "手書き・図形"
        case .text: "テキスト"
        case .studyMarks: "付箋・質問"
        }
    }

    var symbolName: String {
        switch self {
        case .background: "photo"
        case .images: "photo.on.rectangle"
        case .handwriting: "scribble"
        case .text: "textformat"
        case .studyMarks: "graduationcap"
        }
    }

    /// シートの並び（今のアプリと同じ）。
    static let sheetOrder: [PageContentLayer] = [.background, .images, .handwriting, .text, .studyMarks]

    /// 既定でロックしているか（元ページだけ。今のアプリと同じ）。
    var lockedByDefault: Bool { self == .background }
}

/// 手書きのレイヤー1つ。
struct InkLayer: Equatable, Sendable {
    var id: String
    var name: String
    var visible = true
    var locked = false

    init(id: String, name: String, visible: Bool = true, locked: Bool = false) {
        self.id = id
        self.name = name
        self.visible = visible
        self.locked = locked
    }

    var json: FlutterJSON {
        .object(["id": .string(id), "name": .string(name), "visible": .bool(visible), "locked": .bool(locked)])
    }

    init?(json: FlutterJSON) {
        guard case .object(let o) = json, case .string(let id)? = o["id"], !id.isEmpty else { return nil }
        self.id = id
        if case .string(let name)? = o["name"] { self.name = name } else { self.name = "" }
        if case .bool(let v)? = o["visible"] { visible = v }
        if case .bool(let v)? = o["locked"] { locked = v }
    }
}

/// 1ページのレイヤーの設定。
struct PageLayerSettings: Equatable, Sendable {
    static let key = "layers"
    static let visibleKey = "visible"
    static let lockedKey = "locked"
    static let inkKey = "ink"
    static let activeKey = "active"
    /// 線の、レイヤーの id のキー。
    static let strokeLayerKey = "ly"
    /// いちばん下の決まったレイヤーの id（このレイヤーの線は "ly" を持たない）。
    static let baseLayerID = "base"

    static func defaultLayerName(_ number: Int) -> String { "レイヤー \(number)" }
    static var baseLayer: InkLayer { InkLayer(id: baseLayerID, name: defaultLayerName(1)) }

    var visible: [PageContentLayer: Bool]
    var locked: [PageContentLayer: Bool]
    /// 手書きのレイヤー（下から上の順）。空にはしない。
    private(set) var inkLayers: [InkLayer]
    /// 書くレイヤー。いつも inkLayers のどれか。
    private(set) var activeInkLayerID: String

    init() {
        visible = Dictionary(uniqueKeysWithValues: PageContentLayer.allCases.map { ($0, true) })
        locked = Dictionary(uniqueKeysWithValues: PageContentLayer.allCases.map { ($0, $0.lockedByDefault) })
        inkLayers = [Self.baseLayer]
        activeInkLayerID = Self.baseLayerID
    }

    init(inkLayers: [InkLayer], active: String) {
        self.init()
        setInkLayers(inkLayers, active: active)
    }

    /// ページの `extra["layers"]` から読む（無い・読めない項目は既定。今のアプリの fromJson と同じ）。
    init(extra: [String: FlutterJSON]) {
        self.init()
        guard case .object(let object)? = extra[Self.key] else { return }
        if case .object(let map)? = object[Self.visibleKey] {
            for layer in PageContentLayer.allCases {
                if case .bool(let value)? = map[layer.rawValue] { visible[layer] = value }
            }
        }
        if case .object(let map)? = object[Self.lockedKey] {
            for layer in PageContentLayer.allCases {
                if case .bool(let value)? = map[layer.rawValue] { locked[layer] = value }
            }
        }
        var layers: [InkLayer] = []
        if case .array(let items)? = object[Self.inkKey] {
            var seen = Set<String>()
            for item in items {
                guard let layer = InkLayer(json: item), seen.insert(layer.id).inserted else { continue }
                layers.append(layer)
            }
        }
        var active = Self.baseLayerID
        if case .string(let id)? = object[Self.activeKey] { active = id }
        if !layers.isEmpty { setInkLayers(layers, active: active) }
    }

    init(page: StudyPage) {
        self.init(extra: page.extra)
    }

    /// ページの `extra["layers"]` に書く。今のアプリの形（visible・locked は全部の層）で書き、
    /// 手書きのレイヤーは既定（1つだけ・表示・ロックなし）でなければ "ink"・"active" を足す。
    /// `layers` の中のほかの項目は残す。
    func write(into extra: inout [String: FlutterJSON]) {
        var object: [String: FlutterJSON] = [:]
        if case .object(let existing)? = extra[Self.key] { object = existing }
        var visibleMap: [String: FlutterJSON] = [:]
        var lockedMap: [String: FlutterJSON] = [:]
        for layer in PageContentLayer.allCases {
            visibleMap[layer.rawValue] = .bool(isVisible(layer))
            lockedMap[layer.rawValue] = .bool(isLocked(layer))
        }
        object[Self.visibleKey] = .object(visibleMap)
        object[Self.lockedKey] = .object(lockedMap)
        if hasCustomInkLayers {
            object[Self.inkKey] = .array(inkLayers.map(\.json))
            object[Self.activeKey] = .string(activeInkLayerID)
        } else {
            object.removeValue(forKey: Self.inkKey)
            object.removeValue(forKey: Self.activeKey)
        }
        extra[Self.key] = .object(object)
    }

    /// 手書きのレイヤーを既定から変えているか。
    var hasCustomInkLayers: Bool {
        inkLayers != [Self.baseLayer]
    }

    // MARK: 中身の種類の層

    func isVisible(_ layer: PageContentLayer) -> Bool { visible[layer] ?? true }
    func isLocked(_ layer: PageContentLayer) -> Bool { locked[layer] ?? layer.lockedByDefault }
    /// 触って変えられるか（表示していて、ロックしていない。今のアプリの usable と同じ）。
    func isUsable(_ layer: PageContentLayer) -> Bool { isVisible(layer) && !isLocked(layer) }

    // MARK: 手書きのレイヤー

    func inkLayer(id: String) -> InkLayer? { inkLayers.first { $0.id == id } }
    var activeInkLayer: InkLayer { inkLayer(id: activeInkLayerID) ?? inkLayers[0] }

    /// そのレイヤーの線を見せるか（手書きの層とそのレイヤーの両方が表示）。
    func showsInk(layerID: String) -> Bool {
        isVisible(.handwriting) && (inkLayer(id: layerID)?.visible ?? true)
    }

    /// いま書くレイヤーに書けるか（手書きの層とそのレイヤーが表示で、どちらもロックしていない）。
    var canDrawOnActiveLayer: Bool {
        isUsable(.handwriting) && activeInkLayer.visible && !activeInkLayer.locked
    }

    /// 線がどのレイヤーのものか。"ly" が無い・知らない id の線は、決まったレイヤー（無ければいちばん下）。
    func layerID(of stroke: Stroke) -> String {
        if case .string(let id)? = stroke.extra[Self.strokeLayerKey], inkLayer(id: id) != nil { return id }
        return inkLayer(id: Self.baseLayerID) != nil ? Self.baseLayerID : inkLayers[0].id
    }

    /// そのレイヤーの線（ページの線の並びの順のまま）。
    func strokes(_ strokes: [Stroke], inLayer id: String) -> [Stroke] {
        strokes.filter { layerID(of: $0) == id }
    }

    /// 線をレイヤーの順（下から上）に並べ直す。同じレイヤーの中の順は変えない。
    func ordered(_ strokes: [Stroke]) -> [Stroke] {
        guard inkLayers.count > 1 else { return strokes }
        return inkLayers.flatMap { layer in self.strokes(strokes, inLayer: layer.id) }
    }

    /// 見せる線だけを、レイヤーの順に並べたもの（書き出し・サムネイル・AI に渡す絵）。
    func visibleStrokes(_ strokes: [Stroke]) -> [Stroke] {
        guard isVisible(.handwriting) else { return [] }
        guard inkLayers.count > 1 || !inkLayers[0].visible else { return strokes }
        return inkLayers.filter(\.visible).flatMap { layer in self.strokes(strokes, inLayer: layer.id) }
    }

    /// 線にレイヤーの印を付ける（決まったレイヤーは印を外す）。
    func tagged(_ stroke: Stroke, layerID id: String) -> Stroke {
        var copy = stroke
        if id == Self.baseLayerID {
            copy.extra.removeValue(forKey: Self.strokeLayerKey)
        } else {
            copy.extra[Self.strokeLayerKey] = .string(id)
        }
        return copy
    }

    /// レイヤーごとに書き出した線（キャンバスから読んだもの）を、レイヤーの順につなぐ。
    /// 書き出しの無いレイヤーは、前の線（previous）のそのレイヤーの線を使う。
    func merged(_ exported: [String: [Stroke]], previous: [Stroke]) -> [Stroke] {
        inkLayers.flatMap { layer -> [Stroke] in
            guard let list = exported[layer.id] else { return strokes(previous, inLayer: layer.id) }
            return list.map { tagged($0, layerID: layer.id) }
        }
    }

    // MARK: 変える

    /// レイヤーを全部入れ替える（空なら決まったレイヤーだけ。id が重なれば後のものを捨てる）。
    mutating func setInkLayers(_ layers: [InkLayer], active: String) {
        var seen = Set<String>()
        let unique = layers.filter { seen.insert($0.id).inserted }
        inkLayers = unique.isEmpty ? [Self.baseLayer] : unique
        activeInkLayerID = inkLayers.contains { $0.id == active } ? active : inkLayers[inkLayers.count - 1].id
    }

    mutating func setActive(_ id: String) {
        guard inkLayer(id: id) != nil else { return }
        activeInkLayerID = id
    }

    /// 新しいレイヤーをいちばん上に足して、書くレイヤーにする。足したレイヤーを返す。
    @discardableResult
    mutating func addInkLayer(id: String = NoteID.make(), name: String? = nil) -> InkLayer {
        var number = inkLayers.count + 1
        let names = Set(inkLayers.map(\.name))
        while names.contains(Self.defaultLayerName(number)) { number += 1 }
        let layer = InkLayer(id: id, name: name ?? Self.defaultLayerName(number))
        inkLayers.append(layer)
        activeInkLayerID = layer.id
        return layer
    }

    /// レイヤーを消す（最後の1つは消せない）。消したら true。書くレイヤーを消したら、すぐ下（無ければ上）を選ぶ。
    @discardableResult
    mutating func removeInkLayer(id: String) -> Bool {
        guard inkLayers.count > 1, let index = inkLayers.firstIndex(where: { $0.id == id }) else { return false }
        inkLayers.remove(at: index)
        if activeInkLayerID == id {
            activeInkLayerID = inkLayers[max(index - 1, 0)].id
        }
        return true
    }

    /// レイヤーを並べ替える（from・to は下からの番号）。
    mutating func moveInkLayer(from: Int, to: Int) {
        guard inkLayers.indices.contains(from) else { return }
        let layer = inkLayers.remove(at: from)
        inkLayers.insert(layer, at: min(max(to, 0), inkLayers.count))
    }

    mutating func updateInkLayer(id: String, _ change: (inout InkLayer) -> Void) {
        guard let index = inkLayers.firstIndex(where: { $0.id == id }) else { return }
        var layer = inkLayers[index]
        change(&layer)
        layer.id = id
        inkLayers[index] = layer
    }
}

extension StudyPage {
    /// レイヤーの設定（`layers`）。書くと今のアプリの形で書く。
    var layerSettings: PageLayerSettings {
        get { PageLayerSettings(page: self) }
        set { newValue.write(into: &extra) }
    }

    /// 見せていない層・レイヤーを外したページ（書き出し・サムネイル・AI・検索に渡す絵に使う）。
    /// 元ページの層を隠している時は、背景の画像のキーも外す（PDF の背景は、呼ぶ側で `showsBackground` を見る）。
    var visibleForRendering: StudyPage {
        guard extra[PageLayerSettings.key] != nil else { return self }
        let settings = layerSettings
        var page = self
        page.strokes = settings.visibleStrokes(strokes)
        if !settings.isVisible(.images) { page.imageNotes = [] }
        if !settings.isVisible(.text) { page.textNotes = [] }
        if !settings.isVisible(.studyMarks) {
            page.stickers = []
            if page.extra["questions"] != nil { page.extra["questions"] = .array([]) }
        }
        if !settings.isVisible(.background) { page.imageKey = "" }
        return page
    }

    /// 元ページ（背景）の層を見せるか。
    var showsBackground: Bool {
        guard extra[PageLayerSettings.key] != nil else { return true }
        return layerSettings.isVisible(.background)
    }

    /// レイヤーを消して、そのレイヤーの線も消す（最後の1つは消せない）。消したら true。
    @discardableResult
    mutating func removeInkLayer(id: String) -> Bool {
        var settings = layerSettings
        guard settings.inkLayer(id: id) != nil else { return false }
        let doomed = Set(settings.strokes(strokes, inLayer: id).map(\.id))
        guard settings.removeInkLayer(id: id) else { return false }
        strokes.removeAll { doomed.contains($0.id) }
        // 残りの線はレイヤーの順に並べ直す。
        strokes = settings.ordered(strokes)
        layerSettings = settings
        return true
    }

    /// レイヤーを並べ替える（線の並びもレイヤーの順に直す）。
    mutating func moveInkLayer(from: Int, to: Int) {
        var settings = layerSettings
        let before = settings.inkLayers.map(\.id)
        settings.moveInkLayer(from: from, to: to)
        guard settings.inkLayers.map(\.id) != before else { return }
        // 並べ直す前に、各線のレイヤーを決めておく（並べ替えで決まり方は変わらない）。
        strokes = settings.ordered(strokes)
        layerSettings = settings
    }
}
