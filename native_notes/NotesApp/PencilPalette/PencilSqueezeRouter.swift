import CoreGraphics
import Foundation
import UIKit

// Apple Pencil Pro を握ったとき（スクイーズ）・ダブルタップしたときに、何をするかを決める（画面に触らない純粋な計算）。
// システムの設定（設定 > Apple Pencil）とアプリの設定「握ったときの動き」「ダブルタップの動き」を合わせて決める。

// MARK: - システムの設定（UIPencilPreferredAction を、テストしやすい自前の形に写す）

/// システムの設定（UIPencilInteraction.preferredSqueezeAction / preferredTapAction）の値。
enum PencilSystemAction: String, CaseIterable, Sendable {
    case ignore
    case switchEraser
    case switchPrevious
    case showColorPalette
    case showInkAttributes
    case showContextualPalette
    case runSystemShortcut

    init(_ action: UIPencilPreferredAction) {
        switch action {
        case .ignore: self = .ignore
        case .switchEraser: self = .switchEraser
        case .switchPrevious: self = .switchPrevious
        case .showColorPalette: self = .showColorPalette
        case .showInkAttributes: self = .showInkAttributes
        case .showContextualPalette: self = .showContextualPalette
        case .runSystemShortcut: self = .runSystemShortcut
        @unknown default: self = .ignore
        }
    }

    /// 設定アプリでの呼び名に近い言い方（設定の画面の説明に出す）。
    var label: String {
        switch self {
        case .ignore: "オフ"
        case .switchEraser: "現在のツールと消しゴムを切り替える"
        case .switchPrevious: "現在のツールと最後に使用したツールを切り替える"
        case .showColorPalette: "カラーパレットを表示"
        case .showInkAttributes: "インクの属性を表示"
        case .showContextualPalette: "ツールパレットを表示"
        case .runSystemShortcut: "ショートカットを実行"
        }
    }
}

// MARK: - アプリの設定

/// 「握ったときの動き」（アプリの設定）。
enum PencilSqueezeSetting: String, CaseIterable, Sendable {
    /// フリーボード・メモと同じ Apple標準の道具パレット（PencilKit の PKToolPicker。SystemToolPicker.swift）。
    /// iPadOS 26 より前の iPad では「システムの設定に合わせる」と同じ動き。
    case freeform
    case system
    case alwaysPalette
    case eraser
    case previous

    var label: String {
        switch self {
        case .freeform: "フリーボードと同じ（Apple標準）"
        case .system: "システムの設定に合わせる"
        case .alwaysPalette: "いつもパレット"
        case .eraser: "消しゴムに切り替え"
        case .previous: "ひとつ前の道具"
        }
    }
}

/// 「ダブルタップの動き」（アプリの設定）。
enum PencilTapSetting: String, CaseIterable, Sendable {
    case system
    case eraser
    case previous
    case palette
    case off

    var label: String {
        switch self {
        case .system: "システムの設定に合わせる"
        case .eraser: "消しゴムに切り替え"
        case .previous: "ひとつ前の道具"
        case .palette: "パレットを出す"
        case .off: "何もしない"
        }
    }
}

/// 2つの設定の保存（UserDefaults。この端末だけ）。
struct PencilPaletteSettings: Equatable, Sendable {
    static let squeezeKey = "pencilSqueezeAction"
    static let tapKey = "pencilTapAction"
    static let didChange = Notification.Name("PencilPaletteSettings.didChange")

    var squeeze: PencilSqueezeSetting = .freeform
    var tap: PencilTapSetting = .system

    static func load(from defaults: UserDefaults = .standard) -> PencilPaletteSettings {
        PencilPaletteSettings(
            squeeze: defaults.string(forKey: squeezeKey).flatMap(PencilSqueezeSetting.init(rawValue:)) ?? .freeform,
            tap: defaults.string(forKey: tapKey).flatMap(PencilTapSetting.init(rawValue:)) ?? .system
        )
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(squeeze.rawValue, forKey: Self.squeezeKey)
        defaults.set(tap.rawValue, forKey: Self.tapKey)
    }
}

// MARK: - 決めた結果

/// パレットの中身の種類。
enum PencilPaletteMode: Equatable, Sendable {
    /// 道具をすべて（ペン・消しゴム・投げ縄・暗記マーカー・テキスト・囲んで質問・元に戻す・やり直す）。
    case full
    /// ペン（色）だけ。
    case colors
    /// 今のペンの太さ・濃さ（とペン）。
    case inkAttributes
}

/// 握った・ダブルタップしたときにすること。
enum PencilRoute: Equatable, Sendable {
    case showPalette(PencilPaletteMode)
    case dismissPalette
    case selectEraser
    case previousTool
    case ignore
}

/// 握った動きの段階（UIPencilInteraction.Phase を写したもの）。
enum PencilGesturePhase: Sendable {
    case began, changed, ended, cancelled
}

/// 決めるときに要る今の状態。
struct PencilGestureState: Equatable, Sendable {
    var isPaletteShown = false
    var isEraserActive = false
}

enum PencilSqueezeRouter {
    /// 握ったとき。離した時（.ended）だけ動く（Apple の勧め。握り始めで動くと、握り損ねでも道具が変わってしまう）。
    /// システムが「ショートカットを実行」のときは、システムが動かすのでアプリは何もしない。
    /// パレットが出ている時にもう一度握ると閉じる。
    nonisolated static func routeSqueeze(phase: PencilGesturePhase, system: PencilSystemAction,
                                         setting: PencilSqueezeSetting, state: PencilGestureState) -> PencilRoute {
        guard phase == .ended else { return .ignore }
        if system == .runSystemShortcut { return .ignore }
        if state.isPaletteShown { return .dismissPalette }
        let action: PencilSystemAction
        switch setting {
        case .freeform, .system: action = system
        case .alwaysPalette: action = .showContextualPalette
        case .eraser: action = .switchEraser
        case .previous: action = .switchPrevious
        }
        return route(for: action, state: state)
    }

    /// ダブルタップしたとき。パレットが出ている時は閉じる。
    nonisolated static func routeTap(system: PencilSystemAction, setting: PencilTapSetting,
                                     state: PencilGestureState) -> PencilRoute {
        if state.isPaletteShown { return .dismissPalette }
        let action: PencilSystemAction
        switch setting {
        case .system: action = system
        case .eraser: action = .switchEraser
        case .previous: action = .switchPrevious
        case .palette: action = .showContextualPalette
        case .off: action = .ignore
        }
        return route(for: action, state: state)
    }

    /// システムの動きの種類 → すること。消しゴムに切り替えるのは、消しゴムの時なら前の道具へ戻す（切り替え）。
    nonisolated static func route(for action: PencilSystemAction, state: PencilGestureState) -> PencilRoute {
        switch action {
        case .ignore, .runSystemShortcut: .ignore
        case .switchEraser: state.isEraserActive ? .previousTool : .selectEraser
        case .switchPrevious: .previousTool
        case .showColorPalette: .showPalette(.colors)
        case .showInkAttributes: .showPalette(.inkAttributes)
        case .showContextualPalette: .showPalette(.full)
        }
    }
}

// MARK: - 道具の名前と、ひとつ前の道具

/// 道具の名前（パレットとエディタの間で使う）。ペンはペンケースの id。
enum PencilToolID: Hashable, Sendable {
    case pen(String)
    case eraser
    case lasso
    case marker
    case text

    var isEraser: Bool { self == .eraser }

    var penID: String? {
        if case .pen(let id) = self { return id }
        return nil
    }
}

/// 使った道具の履歴（新しい順。同じ道具は1つにまとめる）。「ひとつ前の道具」と「最近のペン」に使う。
struct PencilToolHistory: Equatable, Sendable {
    static let limit = 16
    private(set) var tools: [PencilToolID] = []

    /// 今の道具を記録する（すでに先頭なら何もしない）。
    mutating func record(_ tool: PencilToolID) {
        if tools.first == tool { return }
        tools.removeAll { $0 == tool }
        tools.insert(tool, at: 0)
        if tools.count > Self.limit { tools.removeLast(tools.count - Self.limit) }
    }

    /// 今の道具（current）と違う、いちばん新しい道具。
    /// 消しゴムから戻る時は、消しゴム以外で最後に使った道具（無ければ nil）。
    func previous(from current: PencilToolID) -> PencilToolID? {
        tools.first { $0 != current }
    }

    /// 最近使ったペンの id（新しい順）。
    var recentPenIDs: [String] { tools.compactMap(\.penID) }

    /// ペンケースの id から、パレットに出すペンを選ぶ（多くて limit 本）。
    /// limit 本以下なら全部。多い時は最近使ったものを選び、並びはペンケースの順のまま（指が場所を覚えられるように）。
    /// 今のペン（current）は必ず入れる。
    static func palettePens(allIDs: [String], recent: [String], current: String?, limit: Int = 5) -> [String] {
        guard allIDs.count > limit, limit > 0 else { return allIDs }
        var chosen: [String] = []
        if let current, allIDs.contains(current) { chosen.append(current) }
        for id in recent where allIDs.contains(id) && !chosen.contains(id) && chosen.count < limit {
            chosen.append(id)
        }
        for id in allIDs where !chosen.contains(id) && chosen.count < limit {
            chosen.append(id)
        }
        let set = Set(chosen)
        return allIDs.filter { set.contains($0) }
    }
}
