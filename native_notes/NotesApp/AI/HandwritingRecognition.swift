import CoreGraphics
import Foundation
import PencilKit
import UIKit
import Vision

// 「手書き認識」（今のアプリの handwriting_recognition_service.dart と、iOS 側の AppDelegate.recognizeHandwriting）。
// 手書きだけを白地に描いた絵を、端末の中の Vision で読む（どこにも送らない）。
// 選んだ手書きをテキストボックスに置き換える計算は、今のアプリの DocumentController.convertSelectionToText と同じ。

enum HandwritingRecognizer {
    /// Vision に渡す絵の長い辺の上限（今のアプリと同じ 4096）。
    static let maxSide: CGFloat = 4096

    /// 読む言語（日本語・英語のうち端末が読めるもの。どちらも無ければ読める言語の1つ目）。
    nonisolated static func languages(for request: VNRecognizeTextRequest) -> [String] {
        let preferred = ["ja-JP", "en-US"]
        guard let supported = try? request.supportedRecognitionLanguages() else { return preferred }
        let available = preferred.filter(supported.contains)
        return available.isEmpty ? Array(supported.prefix(1)) : available
    }

    /// 絵の文字を読む（行ごとに改行）。読めなければ nil。重いので裏で呼ぶ。
    nonisolated static func recognize(_ image: CGImage) -> String? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = languages(for: request)
        do {
            try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        } catch {
            return nil
        }
        return (request.results ?? [])
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
    }

    /// PNG などの画像データの文字を読む（今のアプリの recognizePng）。
    nonisolated static func recognize(imageData: Data) -> String? {
        guard let image = UIImage(data: imageData)?.cgImage else { return nil }
        return recognize(image)
    }

    /// 線の外側の枠（線の太さの半分だけ広げる。画像座標）。
    nonisolated static func bounds(of strokes: [Stroke]) -> CGRect? {
        var result = CGRect.null
        for stroke in strokes where !stroke.points.isEmpty {
            let r = MarkerSticker.pointsBounds(stroke.points)
            let half = CGFloat(stroke.width) / 2
            result = result.union(r.insetBy(dx: -half, dy: -half))
        }
        return result.isNull ? nil : result
    }

    /// 線だけを白地に描いた絵（枠の周りに少し余白。長い辺は maxSide まで）。
    nonisolated static func render(_ strokes: [Stroke]) -> CGImage? {
        let ink = strokes.filter { !$0.isMarker }
        guard let inkBounds = bounds(of: ink) else { return nil }
        let pad = max(8, min(inkBounds.width, inkBounds.height) * 0.1)
        let area = inkBounds.insetBy(dx: -pad, dy: -pad)
        let scale = min(2, maxSide / max(area.width, area.height))
        let size = CGSize(width: max(1, (area.width * scale).rounded()), height: max(1, (area.height * scale).rounded()))
        let drawing = InkBridge.drawing(from: ink)
        let inkImage = drawing.image(from: area, scale: scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            UIColor.white.setFill()
            renderer.fill(CGRect(origin: .zero, size: size))
            inkImage.draw(in: CGRect(origin: .zero, size: size))
        }.cgImage
    }

    /// 線を読む。手書きが無ければ空文字、読めなければ nil（今のアプリの recognizePage と同じ）。
    nonisolated static func recognize(strokes: [Stroke]) -> String? {
        let ink = strokes.filter { !$0.isMarker }
        guard !ink.isEmpty else { return "" }
        guard let image = render(ink) else { return nil }
        return recognize(image)
    }

    /// 裏で読んで、メインスレッドで結果を返す。
    static func recognizeInBackground(strokes: [Stroke], completion: @escaping @MainActor @Sendable (String?) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let text = recognize(strokes: strokes)
            Task { @MainActor in completion(text) }
        }
    }
}

/// 選んだ手書きをテキストボックスに置き換える（今のアプリの convertSelectionToText）。
enum HandwritingConversion {
    /// 読んだ文字から、線のあった所に置くテキストボックスを作る。文字の大きさは行の数から決める。
    nonisolated static func textNote(for strokes: [Stroke], text: String, page: StudyPage, now: Date = Date()) -> TextNote? {
        let ink = strokes.filter { !$0.isMarker }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let first = ink.first, let bounds = HandwritingRecognizer.bounds(of: ink) else { return nil }
        let lines = Double(trimmed.components(separatedBy: "\n").count)
        let base = NoteEditApplier.fontSize(for: page)
        let fontSize = min(max(Double(bounds.height) / lines / 1.4, base * 0.6), base * 2.5)
        let rect = CGRect(
            x: bounds.minX,
            y: bounds.minY,
            width: max(bounds.width * 1.15, CGFloat(fontSize * 3)),
            height: bounds.height
        )
        var note = TextNote(id: NoteID.make(), rect: rect, text: trimmed, color: first.color, fontSize: fontSize)
        note.editedAt = Int(now.timeIntervalSince1970 * 1000)
        return note
    }

    /// ページの線（strokeIDs）を消し、読んだ文字のテキストボックスを足す。置き換えたら箱を返す。
    @discardableResult
    nonisolated static func apply(to page: inout StudyPage, strokeIDs: Set<String>, text: String, now: Date = Date()) -> TextNote? {
        let selected = page.strokes.filter { strokeIDs.contains($0.id) && !$0.isMarker }
        guard let note = textNote(for: selected, text: text, page: page, now: now) else { return nil }
        let removing = Set(selected.map(\.id))
        page.strokes.removeAll { removing.contains($0.id) }
        page.textNotes.append(note)
        return note
    }
}
