import UIKit
import UIKit.UIGestureRecognizerSubclass

// ハードウェアキーボードの1文字の道具の切り替え（今のアプリの state/editor_shortcuts.dart と同じ文字）と、
// 指のタップでの元に戻す・やり直す（今のアプリの editor_canvas の _fingerGestureEnd と同じ決まり）。

/// 1文字のショートカット（Goodnotes と同じ。修飾キーなし）。
/// P=ペン1、2=ペン2、E=消しゴム、V=投げ縄、S=図形、T=テキスト、R=定規、I=写真、
/// このアプリだけの道具: M=暗記マーカー、Q=あとで質問、L=レーザーペン。
enum EditorShortcut: String, CaseIterable, Sendable {
    case pen1, pen2, eraser, lasso, shape, text, ruler, photo, marker, question, laser

    /// キー（小文字）→ 道具。当てはまらなければ nil（H などの外したペンのキーは何もしない）。
    static func forInput(_ input: String) -> EditorShortcut? {
        switch input.lowercased() {
        case "p": .pen1
        case "2": .pen2
        case "e": .eraser
        case "v": .lasso
        case "s": .shape
        case "t": .text
        case "r": .ruler
        case "i": .photo
        case "m": .marker
        case "q": .question
        case "l": .laser
        default: nil
        }
    }

    /// キー（UIKeyCommand の input）。
    var input: String {
        switch self {
        case .pen1: "p"
        case .pen2: "2"
        case .eraser: "e"
        case .lasso: "v"
        case .shape: "s"
        case .text: "t"
        case .ruler: "r"
        case .photo: "i"
        case .marker: "m"
        case .question: "q"
        case .laser: "l"
        }
    }

    /// ⌘ を長押しした時の一覧に出す名前。
    var title: String {
        switch self {
        case .pen1: "ペン1"
        case .pen2: "ペン2"
        case .eraser: "消しゴム"
        case .lasso: "投げ縄"
        case .shape: "図形"
        case .text: "テキスト"
        case .ruler: "定規"
        case .photo: "写真を貼る"
        case .marker: "暗記マーカー"
        case .question: "あとで質問"
        case .laser: "レーザーペン"
        }
    }
}

// MARK: - 指のタップで元に戻す・やり直す

/// 2本指・3本指のタップの設定（この端末だけ。今のアプリの gesture2Undo・gesture3Redo と同じ名前、既定はオン）。
enum FingerTapSettings {
    static let undoKey = "notes.gesture2Undo"
    static let redoKey = "notes.gesture3Redo"

    static func undoEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: undoKey) as? Bool ?? true
    }

    static func redoEnabled(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: redoKey) as? Bool ?? true
    }

    static func setUndo(_ on: Bool, _ defaults: UserDefaults = .standard) { defaults.set(on, forKey: undoKey) }
    static func setRedo(_ on: Bool, _ defaults: UserDefaults = .standard) { defaults.set(on, forKey: redoKey) }
}

/// 指のタップでする操作。
enum FingerTapStep: Equatable, Sendable {
    case undo
    case redo
}

/// 指のタップを、元に戻す・やり直すの手順に直す（決まりだけ。テストで確かめる）。
enum FingerTapPolicy {
    /// Apple Pencil を使ってから、これより短い間のタップは手のひらとみなして無視する（今のアプリと同じ1秒）。
    static let pencilQuietTime: TimeInterval = 1.0

    /// - fingers: タップした指の数。
    /// - sincePencil: Apple Pencil を最後に使ってからの時間（使っていなければ nil）。
    /// - editingText: テキストを打っている最中か。
    /// - strokeAddedDuringTap: 指で描く設定で、タップの指が点を描いてしまったか（その点を先に消す）。
    static func steps(fingers: Int, undoEnabled: Bool, redoEnabled: Bool, sincePencil: TimeInterval?,
                      editingText: Bool, strokeAddedDuringTap: Bool) -> [FingerTapStep] {
        guard !editingText else { return [] }
        if let sincePencil, sincePencil < pencilQuietTime { return [] }
        switch fingers {
        case 2 where undoEnabled:
            return strokeAddedDuringTap ? [.undo, .undo] : [.undo]
        case 3 where redoEnabled:
            // 描いてしまった点を消すと、やり直す先は無くなっている（点を消すだけにする）。
            return strokeAddedDuringTap ? [.undo] : [.redo]
        default:
            return []
        }
    }
}

/// Apple Pencil（または指）が最後に触れた時刻を見るだけのジェスチャー（何も認識しない。描き方の邪魔をしない）。
@MainActor
final class PencilActivityRecognizer: UIGestureRecognizer {
    /// 最後に触れていた時刻（CACurrentMediaTime）。
    private(set) var lastPencilTime: CFTimeInterval?
    /// 触れ始めた時（この面を載せた view の座標）。
    var onPencilBegan: ((CGPoint) -> Void)?

    /// - touchTypes: 見る触れ方（既定は Apple Pencil だけ）。
    init(touchTypes: [UITouch.TouchType] = [.pencil]) {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        allowedTouchTypes = touchTypes.map { NSNumber(value: $0.rawValue) }
    }

    var sinceLastPencil: TimeInterval? {
        lastPencilTime.map { CACurrentMediaTime() - $0 }
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        lastPencilTime = CACurrentMediaTime()
        if let touch = touches.first, let view { onPencilBegan?(touch.location(in: view)) }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        lastPencilTime = CACurrentMediaTime()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesEnded(touches, with: event)
        lastPencilTime = CACurrentMediaTime()
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesCancelled(touches, with: event)
        state = .failed
    }
}
