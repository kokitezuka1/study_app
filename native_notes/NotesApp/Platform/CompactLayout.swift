import UIKit

// iPhone・Mac でも使えるようにするための決まり。
// - どの端末で動いているか（iPad・iPhone・Mac）。
// - 指（Mac ではマウス・トラックパッド）で線を描くか。iPhone と Mac には Apple Pencil が無い。
// - 狭い画面（iPhone・Slide Over）での編集画面の道具の並べ方と、本棚の2列をたたむ時の画面の移し方。
// 計算だけの所は Tests/CompactLayoutTests.swift で確かめる。

/// 動いている端末の種類。
enum DeviceKind: Equatable, Sendable {
    case pad
    case phone
    /// Mac（Mac Catalyst、または「Designed for iPad」で iPad のアプリをそのまま動かしている時）。
    case mac
}

@MainActor
enum DevicePlatform {
    /// Mac で動いているか。
    static var isMac: Bool {
        #if targetEnvironment(macCatalyst)
        return true
        #else
        return ProcessInfo.processInfo.isiOSAppOnMac
        #endif
    }

    static var kind: DeviceKind {
        if isMac { return .mac }
        return UIDevice.current.userInterfaceIdiom == .phone ? .phone : .pad
    }
}

// MARK: - 指で描く

/// 指（Mac ではマウス・トラックパッド）で線を描くかの設定。
enum FingerDrawingMode: String, CaseIterable, Sendable {
    /// iPhone と Mac は描く（Apple Pencil が無いため）。iPad は今までどおり Apple Pencil だけ。
    case automatic
    case on
    case off

    /// - pencilOnly: システムの設定「Apple Pencil だけで描く」（設定 › Apple Pencil）。
    ///   iPad の自動はこれに従う（メモ・フリーボードと同じ。Pencil をつないでいなければ指で描く）。
    func allowsFinger(on kind: DeviceKind, pencilOnly: Bool = true) -> Bool {
        switch self {
        case .on: true
        case .off: false
        case .automatic: kind != .pad || !pencilOnly
        }
    }

    /// メニュー・設定に出す名前。自動のときは、いまどちらになっているかも出す。
    func label(on kind: DeviceKind, pencilOnly: Bool = true) -> String {
        switch self {
        case .on: "オン"
        case .off: "オフ（Apple Pencil だけ）"
        case .automatic: allowsFinger(on: kind, pencilOnly: pencilOnly) ? "自動（いまはオン）" : "自動（いまは Apple Pencil だけ）"
        }
    }
}

/// 指で描く設定の保存（UserDefaults。この端末だけ）。
enum FingerDrawingSettings {
    static let key = "notes.fingerDrawing.mode"
    static let didChange = Notification.Name("FingerDrawingSettings.didChange")

    static func load(from defaults: UserDefaults = .standard) -> FingerDrawingMode {
        defaults.string(forKey: key).flatMap(FingerDrawingMode.init(rawValue:)) ?? .automatic
    }

    static func save(_ mode: FingerDrawingMode, to defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: key)
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// 設定の項目の名前（Mac ではマウスで描くので、名前も変える）。
    static func title(on kind: DeviceKind) -> String {
        kind == .mac ? "マウス・トラックパッドで描く" : "指で描く"
    }

    /// いまの端末で、指（マウス）で描くか。
    @MainActor static var allowsFinger: Bool {
        load().allowsFinger(on: DevicePlatform.kind, pencilOnly: systemPrefersPencilOnly)
    }

    /// システムの「Apple Pencil だけで描く」。Pencil をつないだことの無い iPad では false。
    @MainActor static var systemPrefersPencilOnly: Bool {
        UIPencilInteraction.prefersPencilOnlyDrawing
    }

    /// メニュー・設定に出す、いまの設定の名前（自動のときは、システムの設定も入れて決める）。
    @MainActor static func label(for mode: FingerDrawingMode) -> String {
        mode.label(on: DevicePlatform.kind, pencilOnly: systemPrefersPencilOnly)
    }
}

/// 編集画面の外側のスクロールビューが、どの触れ方でスクロールするか。
struct InkScrollPlan: Equatable {
    var isScrollEnabled: Bool
    /// スクロールの指のドラッグが受ける触れ方。
    var panTouchTypes: [UITouch.TouchType]
    /// スクロールに要る指の本数。
    var minimumTouches: Int

    /// - fingerDraws: 指（マウス）で描くか。
    /// - kind: 端末の種類。
    /// - testing: UI テストの「指で描く」（スクロールを止める。今までどおり）。
    static func make(fingerDraws: Bool, kind: DeviceKind, testing: Bool) -> InkScrollPlan {
        if testing {
            return InkScrollPlan(isScrollEnabled: false, panTouchTypes: [.direct], minimumTouches: 1)
        }
        guard fingerDraws else {
            // Apple Pencil だけで描く: 指1本でスクロール（今までどおり）。
            return InkScrollPlan(isScrollEnabled: true, panTouchTypes: [.direct], minimumTouches: 1)
        }
        if kind == .mac {
            // マウスのドラッグは描く。スクロールはトラックパッドの2本指・ホイール（スクロールの出来事で、触れ方ではない）。
            return InkScrollPlan(isScrollEnabled: true, panTouchTypes: [.indirectPointer], minimumTouches: 1)
        }
        // 指1本は描く、2本でスクロール（拡大はもともと2本指）。
        return InkScrollPlan(isScrollEnabled: true, panTouchTypes: [.direct], minimumTouches: 2)
    }
}

// MARK: - 狭い画面の道具の並べ方

/// 狭い画面（iPhone・Slide Over）では、書く道具を下のツールバーに並べる。
enum EditorCompactToolbar {
    /// 1つのボタンの幅のめやす（ポイント）。
    static let slotWidth: CGFloat = 44
    /// ツールバーの左右の余白の合計のめやす。
    static let margins: CGFloat = 32

    /// 下のツールバーに出すペンの数。ペン以外の道具（消しゴム・投げ縄など）は必ず出し、残りの幅にペンを詰める。
    /// 入らないペンは「⋯ › ペン」から選ぶ。ペンが1本以上あれば、少なくとも1本は出す。
    static func visiblePenCount(totalPens: Int, fixedTools: Int, width: CGFloat) -> Int {
        guard totalPens > 0 else { return 0 }
        let usable = (width > 0 ? width : 375) - margins
        let slots = Int((usable / slotWidth).rounded(.down))
        return min(totalPens, max(1, slots - fixedTools))
    }

    /// ボタンの間に伸びる空白をはさむ（両端にも入れて、等間隔に広げる）。
    static func spaced<T>(_ items: [T], space: () -> T) -> [T] {
        guard !items.isEmpty else { return [] }
        var result: [T] = [space()]
        for item in items {
            result.append(item)
            result.append(space())
        }
        return result
    }
}

// MARK: - 本棚の2列をたたむ・広げる

/// 本棚（LibrarySplitViewController）の幅が変わった時、開いているノートを見える側へ移す決まり。
/// 狭い時は「サイドバー → 一覧 → ノート」と押して入る1列、広い時は右の列に「一覧 → ノート」。
enum SplitStackTransfer {
    /// たたむ時: 右の列でノートを開いていれば、右の列の画面を全部、押して入る側（サイドバーの上）へ移す。
    /// 開いていなければ nil（移さない。狭い側はサイドバーのまま）。
    static func stackToCollapse<T>(secondary: [T], isEditor: (T) -> Bool) -> [T]? {
        secondary.contains(where: isEditor) ? secondary : nil
    }

    /// 広げる時: 押して入る側でノートを開いていれば、サイドバーより上の画面を右の列へ移す。
    /// 右の列のいちばん下が一覧でなければ、一覧（makeList）を下に足す（戻る先が要るため）。開いていなければ nil。
    static func stackToExpand<T: AnyObject>(
        compact: [T],
        root: T,
        isEditor: (T) -> Bool,
        isList: (T) -> Bool,
        makeList: () -> T
    ) -> [T]? {
        let rest = compact.filter { $0 !== root }
        guard rest.contains(where: isEditor) else { return nil }
        if let first = rest.first, isList(first) { return rest }
        return [makeList()] + rest
    }
}
