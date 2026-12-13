import Foundation
import UIKit

/// まだ文字の無いページを、家のサーバーの AI（軽いモデル）に読んでもらい、ページの `txt` に書く
/// （今のアプリの「文字を取り込む」と同じ頼み方・同じ置き場所。`txt` は同期でほかの端末にも届く）。
/// - 開いているノートは飛ばす（編集画面の保存とぶつからないように）。
/// - 1ページずつ送り、1冊読み終えるたびにノートを書く。読んだページは端末の読み取りの覚えにも
///   「読んだ」と書き、同じページを端末でもう一度読まない。
@MainActor
final class GlobalSearchAIRunner {
    /// 今のアプリと同じ頼み方。
    nonisolated static let prompt = "この画像に書かれている文字(印刷・手書きの両方)を、読む順に全て書き出してください。説明や前置きは不要で、書かれている文字だけを出力してください。"

    private let store: DocumentStore
    private let index: GlobalSearchIndex
    /// 1ページの絵（JPEG）から文字を返す（テストで差し替える）。
    var reader: @Sendable (Data) async throws -> String = { jpeg in
        try await AIClient().generate(GlobalSearchAIRunner.request(jpeg: jpeg))
    }
    /// ノートが開いているか（開いていれば飛ばす）。
    var isOpen: @MainActor (String) -> Bool = { OpenNoteRegistry.shared.openCount(of: $0) > 0 }

    private var task: Task<Void, Never>?
    /// 何回目の読み取りか（止めた後に終わった古い読み取りが、新しい読み取りを終わらせないように）。
    private var runID = 0
    private(set) var isRunning = false
    /// 読めなかったページの数（最後の1回）。
    private(set) var failures = 0
    /// 開いていて飛ばしたノートの数（最後の1回）。
    private(set) var skippedOpen = 0

    var onProgress: ((Int, Int) -> Void)?
    var onNoteFinished: ((String) -> Void)?
    var onFinish: (() -> Void)?

    init(store: DocumentStore, index: GlobalSearchIndex) {
        self.store = store
        self.index = index
    }

    nonisolated static func request(jpeg: Data) -> AIGenerateRequest {
        AIGenerateRequest(prompt: prompt, images: [jpeg], model: .haiku, timeout: 120)
    }

    /// AI で読むページ（まだ `txt` が無く、背景の絵・PDF・手書きのどれかがあるページ）。
    nonisolated static func wantsAIText(_ page: StudyPage, noteHasPDF: Bool) -> Bool {
        if page.usesTemplate && !page.strokes.contains(where: { !$0.isMarker }) { return false }
        let existing = page.extractedText?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard existing.isEmpty else { return false }
        return page.strokes.contains(where: { !$0.isMarker }) || !page.imageKey.isEmpty || noteHasPDF
    }

    func start(noteIDs: [String], pageCount: Int) {
        guard !isRunning, !noteIDs.isEmpty else { return }
        isRunning = true
        failures = 0
        skippedOpen = 0
        let total = max(pageCount, 1)
        runID += 1
        let id = runID
        onProgress?(0, total)
        task = Task { [weak self] in
            var done = 0
            for noteID in noteIDs {
                guard let self, self.runID == id, !Task.isCancelled else { break }
                done = await self.read(noteID: noteID, done: done, total: total)
                self.onNoteFinished?(noteID)
            }
            // 止めてから次を始めていたら、次の分を終わらせない。
            if let self, self.runID == id { self.finish() }
        }
    }

    func cancel() {
        guard isRunning else { return }
        task?.cancel()
        finish()
    }

    private func finish() {
        guard isRunning else { return }
        isRunning = false
        task = nil
        index.ocrCache.save()
        onFinish?()
    }

    /// 1冊読む。読み終えたページ数（done に足したもの）を返す。
    private func read(noteID: String, done start: Int, total: Int) async -> Int {
        var done = start
        guard !isOpen(noteID) else {
            skippedOpen += 1
            return done
        }
        store.flush(id: noteID)
        guard let document = try? store.load(id: noteID) else { return done }
        let pdfURL = store.pdfURL(noteID: noteID)
        let hasPDF = FileManager.default.fileExists(atPath: pdfURL.path)
        let pages = document.pages.filter { Self.wantsAIText($0, noteHasPDF: hasPDF) }
        guard !pages.isEmpty else { return done }

        var layers = NotePDFLayers()
        layers.images = NotePDFExporter.imageLayer(directory: store.images.directory)
        layers.texts = TextNoteDrawing.layer
        let pageMapURL = store.pageMapURL(noteID: noteID)
        let imageDirectory = store.images.directory
        let renderer = PageJPEGRenderer(pdfURL: pdfURL, pageMapURL: pageMapURL, imageDirectory: imageDirectory, layers: layers)

        var texts: [String: String] = [:]
        let run = reader
        for page in pages {
            if Task.isCancelled { break }
            let jpeg = await Task.detached(priority: .utility) { renderer.jpeg(page) }.value
            if let jpeg, let text = try? await run(jpeg) {
                texts[page.id] = text.trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                failures += 1
            }
            done = min(done + 1, total)
            onProgress?(done, total)
        }
        guard !texts.isEmpty else { return done }
        // 読んでいる間に開かれた・書かれたかもしれないので、書く直前に読み直して、文字だけを足す。
        guard !isOpen(noteID) else {
            skippedOpen += 1
            return done
        }
        store.flush(id: noteID)
        guard var fresh = try? store.load(id: noteID) else { return done }
        var written: [String: String] = [:]
        for index in fresh.pages.indices {
            guard let text = texts[fresh.pages[index].id] else { continue }
            fresh.pages[index].extra["txt"] = .string(text)
            written[fresh.pages[index].id] = ""
        }
        guard !written.isEmpty, (try? store.saveImported(fresh, rawJSON: nil)) != nil else { return done }
        // 端末の読み取りの覚えには空の文字を置く（同じ文字が2回出ないよう。本文は txt から探す）。
        self.index.ocrCache.store(noteID: noteID, pages: fresh.pages, texts: written)
        self.index.invalidate(noteID: noteID)
        NotificationCenter.default.post(name: .secretaryDidEditNote, object: nil, userInfo: ["id": noteID])
        AppServices.shared?.sync.noteSaved(noteID)
        return done
    }
}

/// ページを AI に送る JPEG にする（背景 → 手書き → 画像 → テキスト。長い辺 1568 画素まで）。裏で呼ぶ。
struct PageJPEGRenderer: @unchecked Sendable {
    let pdfURL: URL
    let pageMapURL: URL
    let imageDirectory: URL
    let layers: NotePDFLayers
    private let importer: PDFPageImporter?
    private let pageMap: [String: Int]

    init(pdfURL: URL, pageMapURL: URL, imageDirectory: URL, layers: NotePDFLayers) {
        self.pdfURL = pdfURL
        self.pageMapURL = pageMapURL
        self.imageDirectory = imageDirectory
        self.layers = layers
        importer = try? PDFPageImporter(url: pdfURL)
        pageMap = (try? Data(contentsOf: pageMapURL)).flatMap { try? JSONDecoder().decode([String: Int].self, from: $0) } ?? [:]
    }

    func jpeg(_ page: StudyPage) -> Data? {
        var backgrounds: [NoteBackground] = []
        if let importer, !pageMap.isEmpty {
            backgrounds.append(NotePDFExporter.pdfBackground(importer: importer, pageMap: pageMap))
        }
        backgrounds.append(NotePDFExporter.imageBackground(directory: imageDirectory))
        let longest = CGFloat(max(page.imageWidth, page.imageHeight, 1))
        let scale = min(NotePNGExporter.pixelScale, CGFloat(AIImagePreparer.maxSide) / longest)
        guard let image = NotePNGExporter.render(page: page, layers: layers,
                                                 background: NotePDFExporter.firstBackground(backgrounds), scale: scale) else {
            return nil
        }
        return AIImagePreparer.jpeg(from: image)
    }
}
