import CoreGraphics
import Foundation

// 「画像生成中」の表示を、いつ出して、いつ消すか（画面には触れない）。
//
// 図を待つ時間のほとんどは、Duet が図を書いている間で、その時はまだ図の命令（board_add など）は届いていない。
// だから Duet が先に drawing_wait を送り、図が貼られたら自動で消す。図が来なくても、時間が来たら必ず消える。

/// いま出している「画像生成中」。
struct DrawingWaitNotice: Equatable, Sendable {
    var noteID: String
    /// 図を貼る予定のページ。
    var pageID: String
    /// 図を貼る予定の場所（画像座標）。nil なら、画面の下の小さい札だけを出す。
    var place: CGRect?
    var label = DrawingWait.defaultLabel
    /// この時刻を過ぎたら消す。
    var until: Date
    /// 出した時に、もうノートにあった画像。これに無い画像が増えたら、図が来たと見る。
    var imageIDs: Set<String> = []
}

@MainActor
final class DrawingWait {
    nonisolated static let defaultLabel = "画像生成中"
    /// 出しておく長さ（秒）。
    nonisolated static let defaultSeconds: TimeInterval = 120
    nonisolated static let secondsRange: ClosedRange<TimeInterval> = 5...180
    /// 図の命令が失敗した後に、やり直しを待つ長さ（秒）。
    nonisolated static let retrySeconds: TimeInterval = 60

    private(set) var notice: DrawingWaitNotice?
    /// 出した・消した・替えた。
    var onChange: (() -> Void)?

    func show(_ notice: DrawingWaitNotice) {
        guard notice != self.notice else { return }
        self.notice = notice
        onChange?()
    }

    func hide() {
        guard notice != nil else { return }
        notice = nil
        onChange?()
    }

    /// 図を貼る命令が終わった。できたら消す。失敗なら、やり直しを少しだけ待つ。
    /// ほかのノートへの命令なら何もしない（`noteID` が分からない時は、このノートのものと見る）。
    func drawingEnded(noteID: String?, ok: Bool, now: Date) {
        guard let notice, noteID == nil || noteID == notice.noteID else { return }
        if ok {
            hide()
        } else {
            self.notice?.until = min(notice.until, now.addingTimeInterval(Self.retrySeconds))
        }
    }

    /// 時々呼ぶ。時間が来た・ノートを閉じた・（ほかの端末で貼られるなどして）新しい画像が増えたら消す。
    func check(now: Date, openNoteID: String?, imageIDs: @autoclosure () -> Set<String>) {
        guard let notice else { return }
        if now >= notice.until || openNoteID != notice.noteID || !imageIDs().isSubset(of: notice.imageIDs) { hide() }
    }

    /// 命令の place（[左, 上, 幅] か [左, 上, 幅, 高さ]。割合 0〜1）を、ページの上の枠にする。読めなければ nil。
    /// 表示だけのものなので、はみ出す分は断らずに縮める。
    nonisolated static func rect(_ place: SecretaryJSON?, on page: StudyPage) -> CGRect? {
        guard let list = place?.array, (3...4).contains(list.count) else { return nil }
        let v = list.compactMap(\.number).filter(\.isFinite)
        guard v.count == list.count, (0..<1).contains(v[0]), (0..<1).contains(v[1]), v[2] > 0 else { return nil }
        let w = page.imageWidth, h = page.imageHeight
        guard w > 0, h > 0 else { return nil }
        let width = min(v[2], 1 - v[0]) * w
        let wanted = v.count == 4 && v[3] > 0 ? v[3] * h : width * 0.6
        return CGRect(x: v[0] * w, y: v[1] * h, width: width, height: min(wanted, (1 - v[1]) * h))
    }
}
