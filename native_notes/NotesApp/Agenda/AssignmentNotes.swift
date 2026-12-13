import UIKit

/// 問題のノート（今のアプリの AssignmentService.open・appendAnswers・showAnswersForSelfGrade・_renderPage）。
/// - 開く: PDF の問題は PDF のノート（背景が PDF）に、文章の問題は紙のページの絵にして、フォルダ「問題」に作る。
/// - 提出: 各ページを「問題と手書きを重ねた PNG」にして送る（長い辺 2400 画素まで。今のアプリと同じ）。
/// - 解答: 採点後（自己採点の問題はいつでも）、解答をノートの最後のページに加える。
/// サーバーとのやりとりは Agenda/AssignmentWork.swift の AssignmentService の続き。
@MainActor
enum AssignmentNotes {
    /// 問題のノートを入れるフォルダ（今のアプリと同じ）。
    static let folder = "問題"
    /// 提出するページの長い辺の上限（画素）。
    nonisolated static let maxSide: CGFloat = 2400

    /// この端末にある、問題のノート（ゴミ箱に入っていれば nil）。
    static func note(of assignment: Assignment, store: DocumentStore) -> StudyDocument? {
        guard !assignment.noteId.isEmpty, store.exists(id: assignment.noteId),
              let document = try? store.load(id: assignment.noteId), !document.isTrashed else { return nil }
        return document
    }

    /// 問題のノートを開けるようにする（無ければ作る）。ノートの id を返す。
    static func open(_ assignment: Assignment, service: AssignmentService, store: DocumentStore,
                     progress: ((String) -> Void)? = nil) async throws -> String {
        store.flushAndWait()
        if let existing = note(of: assignment, store: store) {
            await service.markStarted(assignment)
            return existing.id
        }
        guard assignment.hasProblems else { throw AgendaServerError("問題がまだありません") }
        guard service.canSubmit else { throw AgendaServerError.notConnected }
        let title = assignment.displayTitle
        var document: StudyDocument
        if !assignment.problemKey.isEmpty {
            progress?("問題をダウンロードしています…")
            let pdf = try await service.downloadFile(assignment.problemKey)
            progress?("ページを作っています…")
            document = try await importPDF(pdf, title: title, store: store)
        } else {
            progress?("ページを作っています…")
            let pages = try await textPages(PlainMarkdown.plain(assignment.problemsText), title: title,
                                            imageDirectory: store.images.directory)
            document = StudyDocument.blank(title: title)
            document.pages = pages
        }
        document.title = title
        document.subject = assignment.subject
        document.group = folder
        try store.saveImported(document, rawJSON: nil)
        NotificationCenter.default.post(name: .secretaryDidEditNote, object: nil, userInfo: ["id": document.id])
        AppServices.shared?.sync.noteSaved(document.id)
        try await service.attachNote(assignment, noteID: document.id)
        return document.id
    }

    /// PDF の問題を、PDF のノートにする（一時ファイルを通して、ファイルの取り込みと同じ形にする）。
    private static func importPDF(_ data: Data, title: String, store: DocumentStore) async throws -> StudyDocument {
        let folderURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("assignment-\(NoteID.make())", isDirectory: true)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folderURL) }
        let url = folderURL.appendingPathComponent(NoteExportCoordinator.safeFileName(title) + ".pdf")
        try data.write(to: url, options: .atomic)
        return try await NoteFileImporter.importFiles([url], into: store)
    }

    /// 文章を紙のページの絵にして画像の置き場に書き、ページにする（裏で）。
    static func textPages(_ text: String, title: String, imageDirectory: URL) async throws -> [StudyPage] {
        try await Task.detached(priority: .userInitiated) {
            let chunks = SharedTextPages.chunks(text)
            guard !chunks.isEmpty else { throw AgendaServerError("問題の文章が空です") }
            var pages: [StudyPage] = []
            for (index, chunk) in chunks.enumerated() {
                guard let png = SharedTextPages.render(chunk, title: title, pageNumber: index + 1, pageCount: chunks.count) else {
                    throw AgendaServerError("ページを作れませんでした")
                }
                let key = NoteID.make() + ".png"
                try png.write(to: imageDirectory.appendingPathComponent(key), options: .atomic)
                var page = StudyPage(id: NoteID.make(), imageKey: key,
                                     imageWidth: SharedTextPages.width, imageHeight: SharedTextPages.height)
                // 検索用の原文は1ページ目にだけ持たせる。
                if index == 0 { page.extra["txt"] = .string(text) }
                pages.append(page)
            }
            return pages
        }.value
    }

    /// PDF の各ページを JPEG の絵にして画像の置き場に書き、ページにする（裏で。解答を加えるとき）。
    static func pdfImagePages(_ data: Data, imageDirectory: URL) async throws -> [StudyPage] {
        try await Task.detached(priority: .userInitiated) {
            let importer = try PDFPageImporter(data: data)
            var pages: [StudyPage] = []
            for index in 0..<importer.pageCount {
                let image = try importer.renderImage(pageAt: index, pixelsPerPoint: NotePageGeometry.pixelsPerPoint)
                guard let jpeg = UIImage(cgImage: image).jpegData(compressionQuality: 0.85) else {
                    throw AgendaServerError("解答のページを作れませんでした")
                }
                let key = NoteID.make() + ".jpg"
                try jpeg.write(to: imageDirectory.appendingPathComponent(key), options: .atomic)
                pages.append(StudyPage(id: NoteID.make(), imageKey: key,
                                       imageWidth: Double(image.width), imageHeight: Double(image.height)))
            }
            return pages
        }.value
    }

    // MARK: 提出

    /// 提出するページを PNG にする（解答を加えていれば、その前のページまで）。重い描画は裏で。
    static func renderForSubmission(_ document: StudyDocument, assignment: Assignment, service: AssignmentService,
                                    store: DocumentStore) async throws -> [Data] {
        var selected = document.pages
        if service.answersAdded(assignment), let start = service.answersStartPage(assignment), start > 0, start < selected.count {
            selected = Array(selected.prefix(start))
        }
        guard !selected.isEmpty else { throw AgendaServerError("提出するページがありません") }
        let pages = selected
        var drawing = NotePDFLayers()
        drawing.images = NotePDFExporter.imageLayer(directory: store.images.directory)
        drawing.texts = TextNoteDrawing.layer
        let layers = drawing
        let pdfURL = store.pdfURL(noteID: document.id)
        let pageMapURL = store.pageMapURL(noteID: document.id)
        let imageDirectory = store.images.directory
        let rendered: [Data] = try await Task.detached(priority: .userInitiated) {
            var backgrounds: [NoteBackground] = []
            if let importer = try? PDFPageImporter(url: pdfURL),
               let mapData = try? Data(contentsOf: pageMapURL),
               let pageMap = try? JSONDecoder().decode([String: Int].self, from: mapData) {
                backgrounds.append(NotePDFExporter.pdfBackground(importer: importer, pageMap: pageMap))
            }
            backgrounds.append(NotePDFExporter.imageBackground(directory: imageDirectory))
            let background = NotePDFExporter.firstBackground(backgrounds)
            return try pages.map { page in
                guard let image = NotePNGExporter.render(page: page, layers: layers, background: background,
                                                         scale: submissionScale(for: page)),
                      let png = NotePNGExporter.pngData(image) else {
                    throw AgendaServerError("ページを画像にできませんでした")
                }
                return png
            }
        }.value
        return rendered
    }

    /// 提出の画像の倍率（長い辺 2400 画素まで、書き出しの 1.5 倍より大きくしない）。
    nonisolated static func submissionScale(for page: StudyPage) -> CGFloat {
        let longest = CGFloat(max(page.imageWidth, page.imageHeight, 1))
        return min(NotePNGExporter.pixelScale, maxSide / longest)
    }

    // MARK: 解答

    /// 解答をノートの最後に加える（もう加えていれば何もしない）。解答の始まるページ（0から）を返す。
    /// 開いている編集画面は、ファイルが変わった知らせで読み直す。
    @discardableResult
    static func appendAnswers(_ assignment: Assignment, service: AssignmentService, store: DocumentStore) async throws -> Int {
        store.flushAndWait()
        guard var document = note(of: assignment, store: store) else {
            throw AgendaServerError("問題のノートがこの端末にありません")
        }
        if service.answersAdded(assignment) {
            let start = service.answersStartPage(assignment) ?? max(document.pages.count - 1, 0)
            return min(max(start, 0), max(document.pages.count - 1, 0))
        }
        let pages: [StudyPage]
        if !assignment.answerKey.isEmpty {
            let pdf = try await service.downloadFile(assignment.answerKey)
            pages = try await pdfImagePages(pdf, imageDirectory: store.images.directory)
        } else if !assignment.answersText.isEmpty {
            pages = try await textPages(PlainMarkdown.plain(assignment.answersText), title: "\(assignment.displayTitle) 解答",
                                        imageDirectory: store.images.directory)
        } else {
            throw AgendaServerError("解答がありません")
        }
        // 取りに行っている間に書いた線を消さないよう、もう一度読み直してから足す。
        store.flushAndWait()
        if let fresh = note(of: assignment, store: store) { document = fresh }
        let start = document.pages.count
        document.pages.append(contentsOf: pages)
        document.updatedAt = Date()
        try store.saveImported(document, rawJSON: nil)
        service.markAnswersAdded(assignment, start: start)
        NotificationCenter.default.post(name: .noteFileDidChangeOutsideEditor, object: nil, userInfo: ["noteID": document.id])
        NotificationCenter.default.post(name: .secretaryDidEditNote, object: nil, userInfo: ["id": document.id])
        AppServices.shared?.sync.noteSaved(document.id)
        return start
    }

    /// 自分で採点する問題: 解答を加え、「解答確認済み」にする（今のアプリの showAnswersForSelfGrade）。
    static func showAnswersForSelfGrade(_ assignment: Assignment, service: AssignmentService,
                                        store: DocumentStore) async throws -> Int {
        let start = try await appendAnswers(assignment, service: service, store: store)
        if service.canSubmit {
            try? await service.markSelfGraded(service.assignment(id: assignment.assignmentId) ?? assignment)
        }
        return start
    }

    // MARK: 画面の小物

    /// 長い処理の間に出す「…しています」の知らせ。閉じるのは `finish`。
    static func showProgress(_ message: String, on presenter: UIViewController) -> UIAlertController {
        let alert = UIAlertController(title: nil, message: message, preferredStyle: .alert)
        presenter.present(alert, animated: true)
        return alert
    }

    /// 知らせを閉じてから続ける（閉じ切る前に次の画面を出すと出ないため）。
    static func finish(_ alert: UIAlertController, then next: @escaping @MainActor () -> Void) {
        if alert.presentingViewController != nil {
            alert.dismiss(animated: true) { next() }
        } else {
            next()
        }
    }

    static func showError(_ error: Error, on presenter: UIViewController) {
        let alert = UIAlertController(title: "できませんでした", message: error.localizedDescription, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        presenter.present(alert, animated: true)
    }
}
