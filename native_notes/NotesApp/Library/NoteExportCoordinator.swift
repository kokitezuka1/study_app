import UIKit

/// ノートの書き出し（PDF・PNG・印刷・元データの zip）と、元データの zip の読み込み。
/// 本棚の一覧（1冊・選んだノート）と編集画面から使う。
///
/// - 書き出しは1冊ずつ裏で行い、進み具合（何冊目・何%）を出してキャンセルできる。全部できたら1つの共有シート（または印刷）。
///   進み具合は画面の上の細い帯（Platform/ActivityStrip.swift）にも出す。「裏で続ける」で確かめの表示を閉じると、
///   帯だけ残して書き続け、できたら共有シートを出す（その間に画面を閉じても、できたファイルは今のウインドウで渡す）。
/// - 開けないノート・ページの無いノートは飛ばす。
/// - 元データの zip は RawNoteArchive の形（今のアプリと同じ）。ロックしたノートは、1冊なら解除してから、
///   何冊もの時は飛ばす（ロックの中身をそのまま外へ出さないため）。
@MainActor
final class NoteExportCoordinator {
    /// 共有シート・印刷を出す場所。
    enum Anchor {
        case view(UIView?)
        case barItem(UIBarButtonItem)
    }

    /// できたファイルをどうするか。
    enum Action: Equatable {
        case share
        case print
    }

    private weak var presenter: UIViewController?
    private let store: DocumentStore
    private var run: ExportRun?
    private var job: NotePDFExportJob?
    private var alert: UIAlertController?
    private var anchor: Anchor = .view(nil)
    /// zip を作っている途中（止める時に使う）。
    private var rawProgress: Progress?
    /// ロックの解除を待つ間の、出す場所（解除の後で使う）。
    private var pendingAnchor: Anchor = .view(nil)
    /// 画面の上の細い帯（長い処理の知らせ）。
    private var activity: ActivityItem?
    /// 書き出しを始めたウインドウ（「裏で続ける」の間に画面を閉じた時、ここで共有シートを出す）。
    private weak var window: UIWindow?
    /// 書き出しの間は自分を持っておく（「裏で続ける」の間に画面を閉じても、最後まで書いて渡すため）。終われば外す。
    private var keepAlive: NoteExportCoordinator?

    init(presenter: UIViewController, store: DocumentStore) {
        self.presenter = presenter
        self.store = store
    }

    /// 書き出しの途中か（一度に1つだけ）。
    var isBusy: Bool { run != nil || rawProgress != nil }

    // MARK: 書き出しの設定

    /// 書き出しの設定のシートを出し、選んだ形で書き出す（ノートの長押し・編集画面の「書き出す…」）。
    /// currentPage は編集画面で見ているページ（0始まり。「このページ」を選べる）。
    func presentOptions(noteID: String, currentPage: Int? = nil, anchor: Anchor) {
        guard !showBusyMessageIfNeeded(), let presenter else { return }
        pendingAnchor = anchor
        NoteLockFlow.openIfAllowed(noteID: noteID, presenter: presenter) { [weak self] in
            guard let self, let presenter = self.presenter else { return }
            let anchor = self.pendingAnchor
            self.store.flush(id: noteID)
            guard let document = try? self.store.load(id: noteID) else { return }
            let sheet = NoteExportOptionsViewController.makeSheet(
                title: document.title,
                pageCount: document.pages.count,
                currentPage: currentPage
            ) { [weak self] choice in
                guard let self else { return }
                switch choice {
                case .export(let options, let action):
                    self.export(ids: [noteID], options: options, action: action, anchor: anchor)
                case .raw:
                    self.exportRaw(ids: [noteID], anchor: anchor)
                }
            }
            presenter.present(sheet, animated: true)
        }
    }

    // MARK: PDF・PNG・印刷

    /// いくつかのノートを、1冊ずつ順に書き出す。全部できたら1つの共有シート（または印刷）で渡す。
    func export(ids: [String], options: NoteExportOptions = .standardPDF, action: Action = .share, anchor: Anchor) {
        guard !showBusyMessageIfNeeded(), !ids.isEmpty, let presenter else { return }
        // 同じ題名のノートがあっても、ファイル名が重ならないように、書き出しごとのフォルダに置く。
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("note-export-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            showMessage(FileErrorText.message("書き出せませんでした", error))
            return
        }
        store.flushAndWait()
        run = ExportRun(ids: ids, folder: folder, options: options, action: action)
        self.anchor = anchor

        let what = options.format == .png ? "画像" : "PDF"
        let title = "\(what)を書き出しています"
        beginActivity(title, progress: 0, presenter: presenter)
        let alert = UIAlertController(title: title, message: "0%", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "裏で続ける", style: .default) { [weak self] _ in
            // 確かめの表示だけ閉じる（画面の上の帯に進み具合が残る）。
            self?.alert = nil
        })
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel) { [weak self] _ in
            self?.run?.cancelled = true
            self?.job?.cancel()
        })
        self.alert = alert
        // 出し終わってから始める（すぐ終わった時に、出している途中の表示を閉じようとしないように）。
        presenter.present(alert, animated: true) { [weak self] in self?.exportNext() }
    }

    /// 次のノートの書き出しを始める。もう無ければ終える。
    private func exportNext() {
        guard var run else { return }
        while run.index < run.ids.count, !run.cancelled {
            let id = run.ids[run.index]
            if let job = startExport(id: id, run: &run) {
                self.run = run
                self.job = job
                let total = run.ids.count
                let number = run.index + 1
                // 進み具合の表示（0.2秒ごと）。このノートの書き出しが終われば止まる。
                let what = run.options.format == .png ? "画像" : "PDF"
                Task { @MainActor [weak self] in
                    while let self, self.job === job {
                        let fraction = job.progress.fractionCompleted
                        let percent = "\(Int(fraction * 100))%"
                        self.alert?.message = total > 1 ? "\(number) / \(total)冊 ・ \(percent)" : percent
                        self.activity?.update(
                            ExportActivityText.label(what: what, number: number, total: total, fraction: fraction),
                            progress: ExportActivityText.overall(number: number, total: total, fraction: fraction)
                        )
                        try? await Task.sleep(nanoseconds: 200_000_000)
                    }
                }
                return
            }
            run.index += 1
        }
        self.run = run
        finishExports()
    }

    /// 1冊の書き出しを裏で始める（開けない・ページが無いノートは nil）。ファイル名は run の中で重ならないようにする。
    private func startExport(id: String, run: inout ExportRun) -> NotePDFExportJob? {
        guard let document = try? store.load(id: id), !document.pages.isEmpty else { return nil }
        let options = run.options
        let prepared = options.prepared(document)
        guard !prepared.pages.isEmpty else { return nil }
        let name = LibraryOperations.uniqueTitle(Self.safeFileName(document.title), existing: run.usedNames)
        run.usedNames.append(name)

        var full = NotePDFLayers()
        full.images = NotePDFExporter.imageLayer(directory: store.images.directory)
        full.texts = TextNoteDrawing.layer
        let layers = options.layers(full)
        var backgrounds: [NoteBackground] = []
        if options.includeBackground {
            if let importer = try? PDFPageImporter(url: store.pdfURL(noteID: id)),
               let pageMap = Self.pageMap(at: store.pageMapURL(noteID: id)) {
                backgrounds.append(NotePDFExporter.pdfBackground(importer: importer, pageMap: pageMap))
            }
            backgrounds.append(NotePDFExporter.imageBackground(directory: store.images.directory))
        }
        let background: NoteBackground? = backgrounds.isEmpty ? nil : NotePDFExporter.firstBackground(backgrounds)

        switch options.format {
        case .pdf:
            let url = run.folder.appendingPathComponent(name + ".pdf")
            try? FileManager.default.removeItem(at: url)
            if options.usesAnnotationExport {
                // 書き込みを PDF の注釈として残す（PDF のページはベクターのまま）。
                var vectorPages: NotePDFVectorPages?
                if options.includeBackground, let pageMap = Self.pageMap(at: store.pageMapURL(noteID: id)) {
                    vectorPages = NotePDFVectorPages(url: store.pdfURL(noteID: id), pageMap: pageMap)
                }
                return NotePDFAnnotationExporter.start(
                    document: prepared, to: url, layers: layers, background: background,
                    vectorPages: vectorPages, writesAnnotations: options.includeAnnotations
                ) { [weak self] result in
                    Task { @MainActor in self?.exportFinished(result.map { [$0] }) }
                }
            }
            var vectorPages: NotePDFVectorPages?
            if options.includeBackground, let pageMap = Self.pageMap(at: store.pageMapURL(noteID: id)) {
                vectorPages = NotePDFVectorPages(url: store.pdfURL(noteID: id), pageMap: pageMap)
            }
            return NotePDFExporter.start(document: prepared, to: url, layers: layers, background: background,
                                         vectorPages: vectorPages) { [weak self] result in
                Task { @MainActor in self?.exportFinished(result.map { [$0] }) }
            }
        case .png:
            let numbers = options.selectedIndexes(pageCount: document.pages.count).map { $0 + 1 }
            return NotePNGExporter.start(
                document: prepared, pageNumbers: numbers, folder: run.folder, baseName: name,
                layers: layers, background: background
            ) { [weak self] result in
                Task { @MainActor in self?.exportFinished(result) }
            }
        }
    }

    /// 1冊の書き出しが終わった。
    private func exportFinished(_ result: Result<[URL], Error>) {
        job = nil
        guard var run else { return }
        switch result {
        case .success(let urls):
            run.urls += urls
        case .failure(let error):
            if (error as? NotePDFExporter.ExportError) == .cancelled {
                run.cancelled = true
            } else {
                run.failure = error
            }
        }
        run.index += 1
        self.run = run
        exportNext()
    }

    /// 全部終わった（やめた）。できたファイルを共有シート（または印刷）で渡す。
    private func finishExports() {
        let finished = run
        run = nil
        endActivity()
        // self を強く持つ（「裏で続ける」の間に画面を閉じても、共有シートを出し終えるまで残す）。
        dismissAlert { [self] in
            guard let finished else { return }
            if finished.cancelled {
                try? FileManager.default.removeItem(at: finished.folder)
                return
            }
            guard !finished.urls.isEmpty else {
                if let failure = finished.failure {
                    self.showMessage(FileErrorText.message("書き出せませんでした", failure))
                } else {
                    self.showMessage("書き出せるページがありませんでした。")
                }
                return
            }
            switch finished.action {
            case .share:
                self.share(finished.urls)
            case .print:
                let title = finished.urls.count == 1 ? finished.urls[0].deletingPathExtension().lastPathComponent : "ノート"
                self.printFiles(finished.urls, jobName: title)
            }
        }
    }

    // MARK: 元データの zip

    /// ノートを元データの zip にして共有する。何冊もの時、ロックしたノートは飛ばす。
    func exportRaw(ids: [String], anchor: Anchor) {
        guard !showBusyMessageIfNeeded(), !ids.isEmpty, let presenter else { return }
        if ids.count == 1, NoteLock.shared.needsUnlock(ids[0]) {
            pendingAnchor = anchor
            NoteLockFlow.openIfAllowed(noteID: ids[0], presenter: presenter) { [weak self] in
                guard let self else { return }
                self.startRawExport(ids: ids, anchor: self.pendingAnchor)
            }
            return
        }
        let unlocked = ids.filter { !NoteLock.shared.needsUnlock($0) }
        guard !unlocked.isEmpty else {
            showMessage("ロックしたノートは、まとめての書き出しに入れません。1冊ずつ解除して書き出してください。")
            return
        }
        startRawExport(ids: unlocked, anchor: anchor)
    }

    private func startRawExport(ids: [String], anchor: Anchor) {
        guard !isBusy, let presenter else { return }
        store.flushAndWait()
        let titles = ids.compactMap { (try? store.load(id: $0))?.title }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("raw-export-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            showMessage(FileErrorText.message("zip を作れませんでした", error))
            return
        }
        let url = folder.appendingPathComponent(RawNoteArchive.archiveName(titles: titles) + ".zip")
        let locations = RawNoteArchive.Locations(notes: store.directory, images: store.images.directory, pdf: store.pdfDirectory)
        let progress = Progress(totalUnitCount: Int64(ids.count))
        rawProgress = progress
        self.anchor = anchor

        let title = "元データの zip を作っています"
        beginActivity(title, progress: ids.count > 1 ? 0 : nil, presenter: presenter)
        let alert = UIAlertController(title: title, message: ids.count > 1 ? "0 / \(ids.count)冊" : nil,
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "裏で続ける", style: .default) { [weak self] _ in
            self?.alert = nil
        })
        alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel) { _ in progress.cancel() })
        self.alert = alert
        let total = ids.count
        presenter.present(alert, animated: true) { [weak self] in
            // 進み具合（何冊目）。
            if total > 1 {
                Task { @MainActor [weak self] in
                    while let self, self.rawProgress === progress {
                        let done = Int(progress.completedUnitCount)
                        self.alert?.message = "\(done) / \(total)冊"
                        self.activity?.update("\(title) \(done) / \(total)冊",
                                              progress: Double(done) / Double(max(total, 1)))
                        try? await Task.sleep(nanoseconds: 200_000_000)
                    }
                }
            }
            Task { @MainActor [weak self] in
                let result: Result<Int, Error> = await Task.detached(priority: .userInitiated) {
                    Result { try RawNoteArchive.export(noteIDs: ids, from: locations, to: url, progress: progress) }
                }.value
                self?.rawExportFinished(result, url: url, folder: folder)
            }
        }
    }

    private func rawExportFinished(_ result: Result<Int, Error>, url: URL, folder: URL) {
        rawProgress = nil
        endActivity()
        dismissAlert { [self] in
            switch result {
            case .success:
                self.share([url])
            case .failure(let error):
                try? FileManager.default.removeItem(at: folder)
                if (error as? RawNoteArchive.ArchiveError) == .cancelled { return }
                if (error as? RawNoteArchive.ArchiveError) == .nothingToExport {
                    self.showMessage("書き出せるノートがありませんでした。")
                } else {
                    self.showMessage(FileErrorText.message("zip を作れませんでした", error))
                }
            }
        }
    }

    // 元データの zip の読み込みは Import/NoteArchiveImportFlow.swift（同じノートの確かめ・進み具合・終わりの知らせつき）。

    /// 読み込みの失敗を、人に分かる言葉にする。
    static func importErrorMessage(_ error: Error) -> String {
        switch error {
        case RawNoteArchive.ArchiveError.noDocument:
            return "zip の中にノート（document.json）がありません。"
        case RawNoteArchive.ArchiveError.unreadableDocument:
            return "zip の中のノートを読めませんでした。"
        case ZipArchive.ZipError.notAZip, ZipArchive.ZipError.corrupted:
            return "zip が壊れているか、zip ではありません。"
        case ZipArchive.ZipError.unsupported(let what):
            return "この zip は読めません（\(what)）。"
        case ZipArchive.ZipError.checksumMismatch:
            return "zip の中身が壊れています。"
        case ZipArchive.ZipError.limitExceeded(let what):
            return "この zip は読み込めません（\(what)）。"
        case ZipArchive.ZipError.tooLarge:
            return "zip が大きすぎて読めません。"
        default:
            return FileErrorText.message("読み込めませんでした", error)
        }
    }

    // MARK: 渡す

    private func share(_ urls: [URL]) {
        guard let host = topPresenter else { return }
        let activity = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            switch liveAnchor {
            case .barItem(let item):
                popover.sourceItem = item
            case .view(let view):
                let source = view ?? host.view
                popover.sourceView = source
                popover.sourceRect = source?.bounds ?? .zero
            }
        }
        host.present(activity, animated: true)
    }

    private func printFiles(_ urls: [URL], jobName: String) {
        guard let host = topPresenter else { return }
        let controller = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.jobName = jobName
        info.outputType = .general
        controller.printInfo = info
        if urls.count == 1 {
            controller.printingItem = urls[0]
            controller.printingItems = nil
        } else {
            controller.printingItem = nil
            controller.printingItems = urls
        }
        switch liveAnchor {
        case .barItem(let item):
            _ = controller.present(from: item, animated: true, completionHandler: nil)
        case .view(let view):
            guard let source = view ?? host.view else { return }
            _ = controller.present(from: source.bounds, in: source, animated: true, completionHandler: nil)
        }
    }

    private func dismissAlert(then handle: @escaping @MainActor () -> Void) {
        let shown = alert
        alert = nil
        if let shown, shown.presentingViewController != nil {
            shown.dismiss(animated: true) { handle() }
        } else {
            handle()
        }
    }

    private func showMessage(_ text: String) {
        guard let host = topPresenter else { return }
        let alert = UIAlertController(title: nil, message: text, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "OK", style: .default))
        host.present(alert, animated: true)
    }

    // MARK: 裏で続ける（画面の上の帯）

    /// 書き出しの途中なら知らせる（一度に1つだけ）。途中なら true。
    private func showBusyMessageIfNeeded() -> Bool {
        guard isBusy else { return false }
        showMessage("前の書き出しの途中です。終わってから、もう一度選んでください。")
        return true
    }

    private func beginActivity(_ label: String, progress: Double?, presenter: UIViewController) {
        activity?.finish()
        window = presenter.view.window
        activity = ActivityCenter.shared.begin(label, progress: progress, in: window)
        keepAlive = self
    }

    private func endActivity() {
        activity?.finish()
        activity = nil
        keepAlive = nil
    }

    /// 共有シート・知らせを出す画面。始めた画面が画面に出ていればその上（いちばん上のシート）、
    /// 閉じていれば（「裏で続ける」の間に戻った時）、始めたウインドウのいちばん上の画面。
    private var topPresenter: UIViewController? {
        var top: UIViewController?
        if let presenter, presenter.viewIfLoaded?.window != nil {
            top = presenter
        } else {
            top = window?.rootViewController ?? presenter
        }
        while let next = top?.presentedViewController, !next.isBeingDismissed {
            top = next
        }
        return top
    }

    /// 出す場所。始めた画面がもう画面に無ければ、出す画面の真ん中から（消えたボタンを指さない）。
    private var liveAnchor: Anchor {
        if let presenter, presenter.viewIfLoaded?.window != nil { return anchor }
        return .view(nil)
    }

    private static func pageMap(at url: URL) -> [String: Int]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([String: Int].self, from: data)
    }

    /// ファイル名に使えない文字を置き換える。
    static func safeFileName(_ title: String) -> String {
        let cleaned = title.components(separatedBy: CharacterSet(charactersIn: "/:\\?*\"<>|")).joined(separator: "-")
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "ノート" : trimmed
    }
}

/// 書き出しの途中の様子。
private struct ExportRun {
    let ids: [String]
    /// 書き出しごとのフォルダ（一時フォルダの中）。
    let folder: URL
    let options: NoteExportOptions
    let action: NoteExportCoordinator.Action
    /// いま書いている（次に書く）ノートの番号。
    var index = 0
    var urls: [URL] = []
    var usedNames: [String] = []
    var failure: Error?
    var cancelled = false

    init(ids: [String], folder: URL, options: NoteExportOptions, action: NoteExportCoordinator.Action) {
        self.ids = ids
        self.folder = folder
        self.options = options
        self.action = action
    }
}

/// 書き出しの帯の文字と進み具合（UI に触らないので単体テストする）。
enum ExportActivityText {
    /// 「PDFを書き出しています 40%」「PDFを書き出しています 2 / 3冊 ・ 40%」。
    nonisolated static func label(what: String, number: Int, total: Int, fraction: Double) -> String {
        let percent = "\(Int(ActivityCenter.clamp(fraction) * 100))%"
        let head = "\(what)を書き出しています"
        return total > 1 ? "\(head) \(number) / \(total)冊 ・ \(percent)" : "\(head) \(percent)"
    }

    /// 全体の進み具合（0〜1）。number は今の冊（1始まり）、fraction はその冊の進み。
    nonisolated static func overall(number: Int, total: Int, fraction: Double) -> Double {
        guard total > 0 else { return 0 }
        let done = Double(min(max(number - 1, 0), total))
        return ActivityCenter.clamp((done + ActivityCenter.clamp(fraction)) / Double(total))
    }
}
