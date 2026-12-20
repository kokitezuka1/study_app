import UIKit
#if !targetEnvironment(macCatalyst)
import VisionKit
#endif

/// 書類スキャン（VisionKit の書類カメラ）。紙の四隅を見つけて台形を直し、色・白黒などのフィルタも
/// VisionKit の画面で選べる（今のアプリの cunning_document_scanner＋傾き・影の補正の代わり）。
/// Mac（Catalyst）と、カメラの無い端末では使えない（isAvailable が false）。
@MainActor
enum DocumentScanner {
    /// この端末で書類スキャンが使えるか。
    static var isAvailable: Bool {
        #if targetEnvironment(macCatalyst)
        return false
        #else
        return VNDocumentCameraViewController.isSupported
        #endif
    }

    #if !targetEnvironment(macCatalyst)
    /// 出しているスキャン画面の受け手（画面の delegate は弱い参照なので、ここで持つ）。
    private static var active: ScanSession?
    #endif

    /// スキャン画面を出す。撮り終えたら、ページの順に JPEG を渡す（やめた・失敗したときは呼ばない）。
    static func present(from presenter: UIViewController, completion: @escaping @MainActor ([Data]) -> Void) {
        #if targetEnvironment(macCatalyst)
        return
        #else
        guard isAvailable else { return }
        let camera = VNDocumentCameraViewController()
        let session = ScanSession(completion: completion)
        camera.delegate = session
        active = session
        presenter.present(camera, animated: true)
        #endif
    }

    #if !targetEnvironment(macCatalyst)
    fileprivate static func finish(_ session: ScanSession) {
        if active === session { active = nil }
    }
    #endif

    /// スキャンした画像を取り込み（縮めて images/ に書く）、背景にしたページにする。重い所は裏で行う。
    /// 読めなかった画像は飛ばす。進み具合（何枚目）は画面の上の細い帯に出す（Platform/ActivityStrip.swift）。
    static func importPages(_ images: [Data], directory: URL) async -> [StudyPage] {
        let total = images.count
        let activity = ActivityCenter.shared.begin(ImportActivityText.scanLabel(done: 0, total: total), progress: 0)
        defer { activity.finish() }
        var imported: [ImportedImage] = []
        for (index, data) in images.enumerated() {
            let image = await Task.detached(priority: .userInitiated) {
                ImageStore.importImage(data, into: directory)
            }.value
            if let image { imported.append(image) }
            activity.update(ImportActivityText.scanLabel(done: index + 1, total: total),
                            progress: ImportActivityText.fraction(done: index + 1, total: total))
        }
        return ScanPages.pages(from: imported)
    }

    /// スキャンから新しいノートを作って保存する（題名は「スキャン 月/日」。同じ名前があれば「(2)」）。
    static func createNote(from images: [Data], in folder: String, library: LibraryController) async throws -> StudyDocument? {
        let pages = await importPages(images, directory: library.store.images.directory)
        guard !pages.isEmpty else { return nil }
        let title = LibraryOperations.uniqueTitle(
            ScanPages.noteTitle(),
            existing: (library.documents + library.trash).map(\.title)
        )
        var document = LibraryOperations.newNote(title: title, folder: folder, template: nil, imageKey: nil)
        document.pages = pages
        try library.store.saveImported(document, rawJSON: nil)
        library.reload()
        return document
    }
}

/// 取り込みの帯の文字（UI に触らないので単体テストする）。
enum ImportActivityText {
    /// 「ファイル」から読むときの文字。
    nonisolated static func fileLabel(isPDF: Bool) -> String {
        isPDF ? "PDFを読み込んでいます" : "ノートを読み込んでいます"
    }

    /// スキャンを取り込むときの文字（「スキャンを取り込んでいます 2/5」）。
    nonisolated static func scanLabel(done: Int, total: Int) -> String {
        total > 0 ? "スキャンを取り込んでいます \(min(max(done, 0), total))/\(total)" : "スキャンを取り込んでいます"
    }

    /// 共有・ドラッグで来たファイルを取り込むときの文字（「ファイルを取り込んでいます 1/3」）。
    nonisolated static func sharedLabel(done: Int, total: Int) -> String {
        total > 1 ? "ファイルを取り込んでいます \(min(max(done, 0), total))/\(total)" : "ファイルを取り込んでいます"
    }

    /// done / total（0〜1）。total が 0 なら 0。
    nonisolated static func fraction(done: Int, total: Int) -> Double {
        guard total > 0 else { return 0 }
        return min(max(Double(done) / Double(total), 0), 1)
    }
}

/// スキャンした画像をページにする計算（UI に触らないので単体テストする）。
enum ScanPages {
    /// 取り込んだ画像1枚を、1ページ（その画像を背景に敷いた、画像と同じ大きさのページ）にする。
    /// 今のアプリの addPages / createDocument と同じく、ページの座標は画像の画素の大きさ。
    static func pages(from images: [ImportedImage]) -> [StudyPage] {
        images.map { image in
            StudyPage(id: NoteID.make(), imageKey: image.key, imageWidth: image.pixelWidth, imageHeight: image.pixelHeight)
        }
    }

    /// ページを index の位置に入れる（範囲の外は端に寄せる）。入れた最初のページの位置を返す。
    @discardableResult
    static func insert(_ pages: [StudyPage], into document: inout StudyDocument, at index: Int) -> Int {
        let at = min(max(index, 0), document.pages.count)
        document.pages.insert(contentsOf: pages, at: at)
        return at
    }

    /// 新しいノートの題名の元（今のアプリの _quickNoteTitle('スキャン') と同じ「スキャン 月/日」）。
    static func noteTitle(now: Date = Date(), calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.month, .day], from: now)
        return "スキャン \(parts.month ?? 1)/\(parts.day ?? 1)"
    }
}

#if !targetEnvironment(macCatalyst)
/// 書類カメラの受け手。撮った各ページを JPEG にして渡す。
@MainActor
private final class ScanSession: NSObject, @preconcurrency VNDocumentCameraViewControllerDelegate {
    private let completion: @MainActor ([Data]) -> Void

    init(completion: @escaping @MainActor ([Data]) -> Void) {
        self.completion = completion
    }

    func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan) {
        var images: [Data] = []
        for index in 0..<scan.pageCount {
            if let data = scan.imageOfPage(at: index).jpegData(compressionQuality: 0.9) {
                images.append(data)
            }
        }
        let scanned = images
        controller.dismiss(animated: true) { [completion] in
            if !scanned.isEmpty { completion(scanned) }
        }
        DocumentScanner.finish(self)
    }

    func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
        controller.dismiss(animated: true)
        DocumentScanner.finish(self)
    }

    func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
        controller.dismiss(animated: true)
        DocumentScanner.finish(self)
    }
}
#endif
