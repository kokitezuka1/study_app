import CoreGraphics
import ImageIO
import UIKit
import Vision

/// 対応表づくりの進み具合。
struct RefBookProgress: Equatable, Sendable {
    var done = 0
    var total: Int
    /// 低電力モードなどで途中で止めたとき true。
    var paused = false
    var failed = false

    var isRunning: Bool { !paused && !failed }
}

/// 登録した参考書の一覧。端末の中（UserDefaults）に今のアプリの kv `refBooks` と同じ形
/// （{"books": [...], "updated": ISO8601}）で置く。最後に使った参考書は端末ごと。
/// 家のサーバーとの同期は `RefBookSyncBridge`（Sync/）: この端末で変えたら `hasUnsentKv` が立ち、
/// `onLocalSave` で知らせる。届いた値は `applyKv` に渡す。
@MainActor
final class RefBookStore {
    static let shared = RefBookStore()
    static let didChange = Notification.Name("RefBookStoreDidChange")

    static let key = "refBooks"
    static let lastKey = "refBookLast"
    /// この端末で変えて、まだ家のサーバーへ渡していない印（端末ごと）。
    static let unsentKey = "refBooksUnsent"

    private let defaults: UserDefaults
    /// 対応表をつくっている本（id）の進み具合。
    private(set) var progress: [String: RefBookProgress] = [:]
    /// この端末で保存したときに呼ぶ（同期がつなぐ。サーバーから届いた値では呼ばない）。
    var onLocalSave: (@MainActor () -> Void)?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// kv `refBooks` の値（そのまま家のサーバーへ送れる形）。
    var kvValue: [String: Any]? {
        defaults.dictionary(forKey: Self.key)
    }

    var books: [RefBook] {
        guard let list = kvValue?["books"] as? [Any] else { return [] }
        return list.compactMap { ($0 as? [String: Any]).map(RefBook.init(map:)) }
    }

    func book(id: String?) -> RefBook? {
        guard let id else { return nil }
        return books.first { $0.id == id }
    }

    /// 家のサーバーから届いた値を、こちらより新しいときだけ使う（今のアプリの onKv と同じ）。nil は「消された」。
    /// 時刻は Dart の compareTo と同じ並び（UTF-16）で比べる。届いた本は1冊ずつ読み直してから置く
    /// （null などの UserDefaults に置けない値を落とし、読めない本は今のアプリと同じく飛ばす）。
    func applyKv(_ value: [String: Any]?) {
        let mine = kvValue?["updated"] as? String ?? ""
        let theirs = value?["updated"] as? String ?? ""
        if value != nil && SyncJSON.compare(theirs, mine) <= 0 { return }
        let list = value?["books"] as? [Any] ?? []
        let books = list.compactMap { ($0 as? [String: Any]).map(RefBook.init(map:)) }
        let next: [String: Any] = ["books": books.map(\.map), "updated": theirs]
        defaults.set(next, forKey: Self.key)
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    /// 同期の JSON の値で届いたとき（オブジェクトでなければ「消された」と同じ）。
    func applyKv(json value: JSONValue?) {
        guard let value, case .object = value else {
            applyKv(nil)
            return
        }
        applyKv(RefBookJSON.foundation(value) as? [String: Any])
    }

    /// この端末で変えて、まだ送っていないか。
    var hasUnsentKv: Bool { defaults.bool(forKey: Self.unsentKey) }

    /// 送る値（同期の JSON）を取り出し、送った印を付ける。送る分が無ければ nil。
    func takeUnsentKv() -> JSONValue? {
        guard hasUnsentKv else { return nil }
        defaults.removeObject(forKey: Self.unsentKey)
        guard let value = kvValue else { return nil }
        return RefBookJSON.json(value)
    }

    private func save(_ books: [RefBook]) {
        let value: [String: Any] = [
            "books": books.map(\.map),
            "updated": Self.utcTimestamp(Date()),
        ]
        defaults.set(value, forKey: Self.key)
        defaults.set(true, forKey: Self.unsentKey)
        NotificationCenter.default.post(name: Self.didChange, object: self)
        onLocalSave?()
    }

    /// Dart の DateTime.now().toUtc().toIso8601String() と同じ形（…Z、マイクロ秒6桁）。
    nonisolated static func utcTimestamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSSSS'Z'"
        return f.string(from: date)
    }

    /// 同じ id があれば置き換え、なければ末尾に足す。
    func upsert(_ book: RefBook) {
        var current = books
        if let i = current.firstIndex(where: { $0.id == book.id }) {
            current[i] = book
        } else {
            current.append(book)
        }
        save(current)
    }

    func remove(id: String) {
        save(books.filter { $0.id != id })
    }

    /// 最後に貼った参考書の id（端末ごと。同期しない）。
    var lastUsedId: String? {
        get { defaults.string(forKey: Self.lastKey) }
        set {
            if let newValue { defaults.set(newValue, forKey: Self.lastKey) } else { defaults.removeObject(forKey: Self.lastKey) }
        }
    }

    // MARK: 対応表づくり

    private var tasks: [String: Task<Void, Never>] = [:]

    /// PDF の各ページのページ番号を読み、対応表をつくって保存する（裏で1ページずつ）。
    /// 手で直した行は残す。`isBusy` が true の間（ペンで書いている間）は待ち、低電力モードでは止める。
    func buildTable(
        _ book: RefBook,
        document: StudyDocument,
        pageSource: any RefBookPageImageLoading,
        ocr: any RefBookTextRecognizing = VisionRefBookOCR(),
        isBusy: (@MainActor @Sendable () -> Bool)? = nil,
        lowPower: (@MainActor @Sendable () -> Bool)? = nil,
        gapNanoseconds: UInt64 = 200_000_000
    ) {
        if let running = progress[book.id], running.isRunning { return }
        progress[book.id] = RefBookProgress(total: document.pages.count)
        NotificationCenter.default.post(name: Self.didChange, object: self)
        let pages = document.pages
        let bookID = book.id
        let split = book.split
        tasks[bookID] = Task { [weak self] in
            var reads: [RefBookPageRead] = []
            for (i, page) in pages.enumerated() {
                if Task.isCancelled { return }
                let lowPowerNow = lowPower?() ?? ProcessInfo.processInfo.isLowPowerModeEnabled
                if lowPowerNow {
                    self?.progress[bookID]?.paused = true
                    self?.notify()
                    return
                }
                while isBusy?() ?? false {
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
                let spread = refBookPageIsSpread(width: page.imageWidth, height: page.imageHeight)
                let boxes: [RefBookOCRBox]? = await Task.detached(priority: .utility) { () -> [RefBookOCRBox]? in
                    guard let image = pageSource.image(of: page, maxPixel: 1600) else { return nil }
                    return ocr.recognize(image)
                }.value
                let numbers = boxes.map { RefBookPageNumbers.detect($0, spread: spread, split: split) } ?? RefBookPrintedNumbers()
                reads.append(RefBookPageRead(pdfPage: i + 1, spread: spread, numbers: numbers))
                self?.progress[bookID]?.done = i + 1
                self?.notify()
                try? await Task.sleep(nanoseconds: gapNanoseconds)
            }
            guard let self else { return }
            let built = RefBookTable.build(reads)
            // 読んでいる間に直された内容を失わないよう、最新の本に反映する。
            var latest = self.book(id: bookID) ?? book
            latest.rtl = built.rtl
            latest.entries = RefBook.sortedByPage(latest.entries.filter(\.manual) + built.entries)
            self.upsert(latest)
            self.progress[bookID] = nil
            self.tasks[bookID] = nil
            self.notify()
        }
    }

    private func notify() {
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }
}

// MARK: - ページの画像と文字認識

/// ノートのページの画像を取り出す（裏のスレッドで呼ぶ）。
protocol RefBookPageImageLoading: Sendable {
    func image(of page: StudyPage, maxPixel: Int) -> CGImage?
}

/// 文字認識（裏のスレッドで呼ぶ）。読めなければ nil。
protocol RefBookTextRecognizing: Sendable {
    func recognize(_ image: CGImage) -> [RefBookOCRBox]?
}

/// このアプリのノートのページの画像: PDF から作ったノートは PDF のページを、
/// 今のアプリから読み込んだノートはページの画像（`img`）を使う。
struct NotesRefBookPageSource: RefBookPageImageLoading {
    /// ノートの PDF（`pdf/<id>.pdf`）と対応表（`pdf/<id>.pages.json`）。
    var pdfURL: URL?
    var pageMapURL: URL?
    /// ページの画像の置き場（DocumentStore.images.directory）。
    var imagesDirectory: URL

    /// `store` の場所から、ノート `noteID` の分を作る。
    @MainActor
    static func make(store: DocumentStore, noteID: String) -> NotesRefBookPageSource {
        NotesRefBookPageSource(
            pdfURL: store.pdfURL(noteID: noteID),
            pageMapURL: store.pageMapURL(noteID: noteID),
            imagesDirectory: store.images.directory
        )
    }

    func image(of page: StudyPage, maxPixel: Int) -> CGImage? {
        if let pdfURL, let pageMapURL, FileManager.default.fileExists(atPath: pdfURL.path),
           let index = PDFPageMapFile.read(pageMapURL)[page.id],
           let importer = try? PDFPageImporter(url: pdfURL),
           let size = try? importer.pageSize(at: index) {
            let longest = max(size.width, size.height)
            let ppp = longest > 0 ? Double(maxPixel) / longest : 2
            if let image = try? importer.renderImage(pageAt: index, pixelsPerPoint: min(ppp, 4)) { return image }
        }
        return PageBackgroundImage.load(page, directory: imagesDirectory, maxPixel: maxPixel)
    }
}

/// 参考書ごとにノートが違うので、ノートの id からページの画像の取り出し方を作る。
struct RefBookPageSources: Sendable {
    var make: @Sendable (String) -> any RefBookPageImageLoading

    /// このアプリの保存場所（Documents/notes）から。
    @MainActor
    static func notes(_ store: DocumentStore) -> RefBookPageSources {
        let pdfDirectory = store.pdfDirectory
        let images = store.images.directory
        return RefBookPageSources { noteID in
            NotesRefBookPageSource(
                pdfURL: DocumentStore.pdfFile(in: pdfDirectory, noteID: noteID),
                pageMapURL: DocumentStore.pageMapFile(in: pdfDirectory, noteID: noteID),
                imagesDirectory: images
            )
        }
    }
}

/// Vision の文字認識（端末の中で。速さ優先）。位置は左上が0の0〜1に直す。
struct VisionRefBookOCR: RefBookTextRecognizing {
    func recognize(_ image: CGImage) -> [RefBookOCRBox]? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .fast
        request.recognitionLanguages = ["ja-JP", "en-US"]
        request.usesLanguageCorrection = false
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }
        let results = request.results ?? []
        return results.compactMap { observation -> RefBookOCRBox? in
            guard let text = observation.topCandidates(1).first?.string else { return nil }
            let b = observation.boundingBox
            return RefBookOCRBox(text: text, left: Double(b.minX), top: Double(1 - b.maxY), width: Double(b.width), height: Double(b.height))
        }
    }
}

/// 裏のスレッドから画像を受け取るための箱。
final class RefBookImageBox: @unchecked Sendable {
    let image: CGImage

    init(_ image: CGImage) {
        self.image = image
    }
}

enum RefBookImage {
    /// 見開きの画像から、左か右の半分だけを切り取る。side が 0（全体）ならそのまま返す。
    static func cropHalf(_ image: CGImage, side: Int, split: Double = 0.5) -> CGImage? {
        guard side != RefBookLocation.whole else { return image }
        let w = Double(image.width)
        let cut = (w * split).rounded()
        let rect = side == RefBookLocation.left
            ? CGRect(x: 0, y: 0, width: cut, height: Double(image.height))
            : CGRect(x: cut, y: 0, width: w - cut, height: Double(image.height))
        return image.cropping(to: rect)
    }

    /// 貼る用の PNG。
    static func pngData(_ image: CGImage) -> Data? {
        UIImage(cgImage: image).pngData()
    }
}
