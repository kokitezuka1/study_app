import Foundation

/// この端末で、まだ読み取っていないページの文字を読む（今のアプリの「手書きを取り込む」「テキストを取り込む」に当たる）。
/// 読み方はノート内検索と同じ PageTextIndex（Vision・PDF の文字。端末の中だけ）。1冊ずつ順に読み、
/// 読んだ文字は GlobalSearchOCRCache に覚える（ノートの JSON には書かない）。
@MainActor
final class GlobalSearchOCRRunner {
    private let store: DocumentStore
    private let index: GlobalSearchIndex
    private var current: PageTextIndex?
    private var queue: [String] = []
    private var done = 0
    private var total = 0
    private(set) var isRunning = false

    /// 読んだページの数, 全体。
    var onProgress: ((Int, Int) -> Void)?
    /// 1冊読み終えるたび（索引を読み直す合図）。
    var onNoteFinished: ((String) -> Void)?
    /// 全部終わった・止めた。
    var onFinish: (() -> Void)?

    init(store: DocumentStore, index: GlobalSearchIndex) {
        self.store = store
        self.index = index
    }

    func start(noteIDs: [String], pageCount: Int) {
        guard !isRunning, !noteIDs.isEmpty else { return }
        isRunning = true
        queue = noteIDs
        done = 0
        total = max(pageCount, 1)
        onProgress?(done, total)
        next()
    }

    func cancel() {
        guard isRunning else { return }
        queue.removeAll()
        current?.cancel()
        current = nil
        isRunning = false
        index.ocrCache.save()
        onFinish?()
    }

    private func next() {
        guard isRunning else { return }
        guard !queue.isEmpty else {
            isRunning = false
            current = nil
            index.ocrCache.save()
            onFinish?()
            return
        }
        let noteID = queue.removeFirst()
        guard let document = try? store.load(id: noteID) else {
            next()
            return
        }
        let pdfURL = store.pdfURL(noteID: noteID)
        let hasPDF = FileManager.default.fileExists(atPath: pdfURL.path)
        let cache = index.ocrCache
        let pages = document.pages.filter {
            GlobalSearchOCRCache.wantsRecognition($0, noteHasPDF: hasPDF) && !cache.hasEntry(noteID: noteID, page: $0)
        }
        guard !pages.isEmpty else {
            next()
            return
        }
        let reader = PageTextIndex(imageDirectory: store.images.directory, pdfURL: pdfURL, pageMapURL: store.pageMapURL(noteID: noteID))
        current = reader
        let base = done
        reader.index(
            pages,
            progress: { [weak self] count, _ in
                guard let self, self.isRunning, self.current === reader else { return }
                self.done = min(base + count, self.total)
                self.onProgress?(self.done, self.total)
            },
            completion: { [weak self] in
                guard let self, self.isRunning, self.current === reader else { return }
                let layouts = reader.cachedLayouts(for: pages)
                var texts: [String: String] = [:]
                for page in pages {
                    // 読んで文字が無かったページも空の文字として覚え、次から読まない。
                    texts[page.id] = layouts[page.id]?.fullText ?? ""
                }
                cache.store(noteID: noteID, pages: document.pages, texts: texts)
                self.index.invalidate(noteID: noteID)
                self.done = min(base + pages.count, self.total)
                self.onProgress?(self.done, self.total)
                self.onNoteFinished?(noteID)
                self.next()
            }
        )
    }
}
