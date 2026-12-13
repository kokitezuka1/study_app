import Foundation

/// 書き出しの形式（今のアプリの ExportFormat と同じ）。
enum NoteExportFormat: String, CaseIterable, Sendable {
    case pdf
    case png

    var label: String {
        switch self {
        case .pdf: "PDF"
        case .png: "画像（PNG）"
        }
    }
}

/// 書き出しの細かい設定（今のアプリの「共有・書き出し」のポップオーバーと同じ: 範囲・形式・書き込み・背景）。
struct NoteExportOptions: Equatable, Sendable {
    var format: NoteExportFormat = .pdf
    /// 書き出すページ（0始まり・小さい順）。nil なら全部。
    var pageIndexes: [Int]?
    /// 手書き・テキスト・貼った画像・暗記マーカーを含める。
    var includeAnnotations = true
    /// ページの背景（PDF・プリントの写真・罫線などのテンプレート）を含める。外すと白地。
    var includeBackground = true
    /// PDF で、書き込み（線・テキスト）を絵に焼き込まず「PDF の注釈」として残す。PDF のページはそのまま（ベクター）。
    /// ほかの iPad・GoodNotes・ファイルアプリのマークアップで消せる（NotePDFAnnotationExporter）。PNG では使わない。
    var keepsInkAsAnnotations = false

    init(format: NoteExportFormat = .pdf, pageIndexes: [Int]? = nil, includeAnnotations: Bool = true, includeBackground: Bool = true,
         keepsInkAsAnnotations: Bool = false) {
        self.format = format
        self.pageIndexes = pageIndexes
        self.includeAnnotations = includeAnnotations
        self.includeBackground = includeBackground
        self.keepsInkAsAnnotations = keepsInkAsAnnotations
    }

    /// 注釈として残す書き出しを使うか（PDF の時だけ）。
    var usesAnnotationExport: Bool {
        format == .pdf && keepsInkAsAnnotations
    }

    /// 今までの「PDFで書き出す」（全部・書き込みと背景を含める）。
    static let standardPDF = NoteExportOptions()

    /// 「1-3, 5」のようなページ範囲を、0始まりの番号の並びにする（今のアプリの parsePageRange と同じ）。
    /// 「、」「〜」「~」「ー」も読む。範囲外は切り捨て、重なりは除く。読めない・1つも無い時は nil。
    static func parsePageRange(_ text: String, pageCount: Int) -> [Int]? {
        let normalized = text
            .replacingOccurrences(of: "、", with: ",")
            .replacingOccurrences(of: "，", with: ",")
            .replacingOccurrences(of: "〜", with: "-")
            .replacingOccurrences(of: "~", with: "-")
            .replacingOccurrences(of: "ー", with: "-")
            .replacingOccurrences(of: "－", with: "-")
        var result = Set<Int>()
        for raw in normalized.split(separator: ",") {
            // 全角の数字も読む。
            let part = raw.trimmingCharacters(in: .whitespaces).applyingTransform(.fullwidthToHalfwidth, reverse: false)
                ?? raw.trimmingCharacters(in: .whitespaces)
            if part.isEmpty { continue }
            let ends = part.split(separator: "-", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard ends.count == 1 || ends.count == 2,
                  let first = Int(ends[0]), ends[0].allSatisfy(\.isASCII) else { return nil }
            var a = first
            var b = first
            if ends.count == 2 {
                guard let second = Int(ends[1]), ends[1].allSatisfy(\.isASCII) else { return nil }
                b = second
            }
            if a > b { swap(&a, &b) }
            // 大きすぎる範囲でも、ページの数の分だけ数える。
            let low = max(a, 1)
            let high = min(b, pageCount)
            if low <= high {
                for number in low...high { result.insert(number - 1) }
            }
        }
        return result.isEmpty ? nil : result.sorted()
    }

    /// ページ範囲を「1-3, 5」の形で書く（設定の画面の初めの値）。
    static func rangeText(_ indexes: [Int]) -> String {
        let sorted = Array(Set(indexes)).sorted()
        var parts: [String] = []
        var index = 0
        while index < sorted.count {
            var end = index
            while end + 1 < sorted.count, sorted[end + 1] == sorted[end] + 1 { end += 1 }
            parts.append(end == index ? "\(sorted[index] + 1)" : "\(sorted[index] + 1)-\(sorted[end] + 1)")
            index = end + 1
        }
        return parts.joined(separator: ", ")
    }

    /// 書き出すページの番号（0始まり）。範囲が無い・ページの外だけの時は全部。
    func selectedIndexes(pageCount: Int) -> [Int] {
        let all = Array(0..<max(pageCount, 0))
        guard let pageIndexes else { return all }
        let kept = pageIndexes.filter { $0 >= 0 && $0 < pageCount }
        return kept.isEmpty ? all : kept
    }

    /// 書き出す形にしたノート（選んだページだけ。書き込みを含めない時は線を消す）。
    func prepared(_ document: StudyDocument) -> StudyDocument {
        var copy = document
        let indexes = selectedIndexes(pageCount: document.pages.count)
        copy.pages = indexes.map { document.pages[$0] }
        if !includeAnnotations {
            for index in copy.pages.indices { copy.pages[index].strokes = [] }
        }
        return copy
    }

    /// 重ねる層（書き込みを含めない時は空）。
    func layers(_ full: NotePDFLayers) -> NotePDFLayers {
        includeAnnotations ? full : NotePDFLayers()
    }

    /// 背景（含めない時は nil で白地）。
    func background(_ full: NoteBackground?) -> NoteBackground? {
        includeBackground ? full : nil
    }
}
