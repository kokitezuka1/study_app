import CoreGraphics
import Foundation

/// 新しい命令（読む・ノート・カード・予定・まとめて実行）で共通に使う小さな道具。
enum SecretaryActionSupport {
    /// YYYY-MM-DD の形で、実在する日付か（だめなら今のアプリと同じ文で断る）。
    static func checkDate(_ s: String) throws -> String {
        let text = s.trimmingCharacters(in: .whitespaces)
        let parts = text.split(separator: "-", omittingEmptySubsequences: false)
        let ok = parts.count == 3 && parts[0].count == 4 && parts[1].count == 2 && parts[2].count == 2
            && parts.allSatisfy { $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) }
        guard ok, let day = AgendaTime.day(text), AgendaTime.dateKey(day) == text else {
            throw SecretaryActionError("日付は YYYY-MM-DD の形にしてください: \(s)")
        }
        return text
    }

    /// 前後の空白を取った文字（引数に無ければ nil）。
    static func trimmed(_ a: SecretaryObject, _ key: String) -> String? {
        a.secString(key)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 文字の配列（文字でない項目・空の項目は除く）。
    static func strings(_ value: SecretaryJSON?) -> [String] {
        (value?.array ?? []).compactMap { $0.string?.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    /// 割合（0〜1）で受け取った枠を、ページの画像座標にする。指定の無い値は fallback（画像座標）のまま。
    static func rect(_ a: SecretaryObject, page: StudyPage, fallback: CGRect) -> CGRect {
        let w = page.imageWidth, h = page.imageHeight
        var r = fallback
        if let x = a.secNumber("x") { r.origin.x = SecretaryStandardActions.clamp(x, 0, 0.98) * w }
        if let y = a.secNumber("y") { r.origin.y = SecretaryStandardActions.clamp(y, 0, 0.98) * h }
        if let width = a.secNumber("width") { r.size.width = SecretaryStandardActions.clamp(width, 0.005, 1) * w }
        if let height = a.secNumber("height") { r.size.height = SecretaryStandardActions.clamp(height, 0.005, 1) * h }
        return r
    }

    /// 枠を割合（0〜1）で表す（読む命令の出力用）。
    static func ratioJSON(_ r: CGRect, page: StudyPage) -> SecretaryJSON {
        let w = max(page.imageWidth, 1), h = max(page.imageHeight, 1)
        func r3(_ v: Double) -> Double { (v * 1000).rounded() / 1000 }
        return .array([.number(r3(Double(r.minX) / w)), .number(r3(Double(r.minY) / h)),
                       .number(r3(Double(r.width) / w)), .number(r3(Double(r.height) / h))])
    }

    /// 色の文字（0xAARRGGBB）。
    static func hex(_ argb: Int) -> String {
        String(format: "0x%08X", UInt32(truncatingIfNeeded: argb))
    }

    /// 色の引数（0〜0xFFFFFFFF）。
    static func color(_ a: SecretaryObject, _ key: String = "color") throws -> Int? {
        guard let c = a.secInt(key) else { return nil }
        if c < 0 || c > 0xFFFF_FFFF { throw SecretaryActionError("色は 0xAARRGGBB にしてください") }
        return c
    }

    /// 付箋のラベル（今のアプリの Sticker.label。extra に入っている）。
    static func stickerLabel(_ s: MarkerSticker) -> String {
        if case .string(let l)? = s.extra["label"] { return l }
        return ""
    }

    /// ページの手書きの線のうち、蛍光ペンの数。
    static func markerCount(_ page: StudyPage) -> Int {
        page.strokes.reduce(0) { $0 + ($1.isMarker ? 1 : 0) }
    }

    /// ノートのフォルダの道筋（ゴミ箱も含む全ノートの group）。
    @MainActor
    static func groups(_ repo: SecretaryNoteRepository) -> [String] {
        repo.allNotes().map(\.group).filter { !$0.isEmpty }
    }

    /// 今あるフォルダ（保存したもの + ノートが入っているもの）。
    @MainActor
    static func allFolders(_ c: SecretaryActionContext) throws -> Set<String> {
        try c.resources.requireFolders().tree.allFolders(groups: groups(c.repo))
    }
}
