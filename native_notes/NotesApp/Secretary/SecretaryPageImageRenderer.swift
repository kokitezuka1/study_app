import CoreGraphics
import Foundation
import PDFKit
import PencilKit
import UIKit

// page_image の絵を描く所と、アプリの画面・同期につなぐ所。
// 「ノートへの質問」の絵（AIPageImageRenderer）は、蛍光ペンと付箋を描かず、作った絵を覚えて使い回す。
// こちらは採点に使うので、画面と同じ重なりで、毎回今の中身から描く。

/// ページを、画面と同じ重なり（紙 → 貼った画像 → 手書き・蛍光ペン → 文字 → 付箋）の絵にする。
struct SecretaryPageImageRenderer: Sendable {
    let imageDirectory: URL
    let pdfURL: URL
    let pageMapURL: URL

    /// 絵の長い辺の上限（ピクセル）。
    static let maxSide: CGFloat = 1568
    /// 送る JPEG の大きさの上限。超えたら縮める。
    static let maxBytes = 1_000_000
    /// 小さな枠を大きくするときの、画像座標1つあたりの画素の上限。
    static let maxScale: CGFloat = 4

    /// 裏で呼ぶ（PDF と大きな画像を描くので重い）。
    nonisolated func image(_ request: SecretaryPageImageRequest) -> SecretaryPageImage? {
        let page = request.page
        guard page.imageWidth > 0, page.imageHeight > 0 else { return nil }
        let map = page.usesTemplate ? [:] : PDFPageMapFile.read(pageMapURL)
        let pdf = map[page.id] == nil ? nil : PDFDocument(url: pdfURL)
        let pdfPage = map[page.id].flatMap { pdf?.page(at: $0) }
        guard let drawn = draw(request, pdfPage: pdfPage) else { return nil }
        // 背景があるはず: PDF のページに対応している、または画像のキーがある（隠した層は数えない）。
        let expects = page.showsBackground && (map[page.id] != nil || !page.imageKey.isEmpty)
        for side in [Int(Self.maxSide), 1280, 1024, 800] {
            guard let data = AIImagePreparer.jpeg(from: drawn.image, maxSide: side) else { return nil }
            if data.count > Self.maxBytes, side > 800 { continue }
            let k = min(1, Double(side) / Double(max(drawn.image.width, drawn.image.height)))
            return SecretaryPageImage(
                jpeg: data, width: Int((Double(drawn.image.width) * k).rounded()),
                height: Int((Double(drawn.image.height) * k).rounded()),
                backgroundMissing: expects && !drawn.hasBackground
            )
        }
        return nil
    }

    nonisolated func draw(_ request: SecretaryPageImageRequest, pdfPage: PDFPage?) -> (image: CGImage, hasBackground: Bool)? {
        // 隠した層・レイヤーは、画面と同じく描かない。ページの外に広げたページは、使った所まで描く。
        let page = request.page.visibleForRendering
        let area = PageExportArea.rect(for: page)
        var rect = area
        if let crop = request.crop {
            rect = CGRect(x: area.minX + crop.minX * area.width, y: area.minY + crop.minY * area.height,
                          width: crop.width * area.width, height: crop.height * area.height)
        }
        guard rect.width >= 1, rect.height >= 1 else { return nil }
        let scale = min(Self.maxSide / max(rect.width, rect.height), Self.maxScale)
        let size = CGSize(width: max(1, (rect.width * scale).rounded()), height: max(1, (rect.height * scale).rounded()))

        let paper = CGRect(x: 0, y: 0, width: page.imageWidth, height: page.imageHeight)
        let backgroundSide = min(CircleAskPageRenderer.maxBackgroundSide, max(paper.width, paper.height) * scale)
        var background: CGImage?
        if request.page.showsBackground {
            background = pdfPage.flatMap { CircleAskPageRenderer.renderPDF($0, pageSize: paper.size, longSide: backgroundSide) }
                ?? PageBackgroundImage.load(page, directory: imageDirectory, maxPixel: max(1, Int(backgroundSide.rounded(.up))))
        }
        // 暗い見た目の設定だと PencilKit が黒い線を白く描くので、明るい見た目で描く（紙はいつも白）。
        var ink: CGImage?
        if !page.strokes.isEmpty {
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                ink = InkBridge.drawing(from: page.strokes).image(from: rect, scale: scale).cgImage
            }
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: size, format: format).image { renderer in
            let context = renderer.cgContext
            context.interpolationQuality = .high
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(CGRect(origin: .zero, size: size))
            // ここから先はページの画像座標（左上が原点・y が下向き）。
            context.scaleBy(x: size.width / rect.width, y: size.height / rect.height)
            context.translateBy(x: -rect.minX, y: -rect.minY)
            context.clip(to: rect)
            if let background { NotePDFExporter.drawUpright(background, in: paper, in: context) }
            NotePDFExporter.imageLayer(directory: imageDirectory)(page, context)
            if let ink { NotePDFExporter.drawUpright(ink, in: rect, in: context) }
            TextNoteDrawing.layer(page, context)
            Self.drawStickers(page.stickers, revealed: request.revealedStickers, in: context)
        }
        return image.cgImage.map { ($0, background != nil) }
    }

    /// 付箋（暗記マーカー）。隠れている付箋は塗り、めくってある付箋は薄く重ねる（PageCanvasView の layoutStickers と同じ）。
    nonisolated static func drawStickers(_ stickers: [MarkerSticker], revealed: Set<String>, in context: CGContext) {
        for sticker in stickers {
            let shown = revealed.contains(sticker.id)
            let base = InkBridge.uiColor(sticker.color)
            let color = (shown ? base.withAlphaComponent(0.38) : base).cgColor
            context.saveGState()
            if shown { context.setBlendMode(.multiply) }
            let line = sticker.centerline()
            if let width = sticker.maskWidth, let first = line.first {
                context.setLineCap(.round)
                context.setLineJoin(.round)
                context.setLineWidth(width)
                context.setStrokeColor(color)
                context.move(to: first)
                if line.count == 1 { context.addLine(to: first) }
                for point in line.dropFirst() { context.addLine(to: point) }
                context.strokePath()
            } else {
                context.setFillColor(color)
                context.fill(sticker.rect)
            }
            context.restoreGState()
        }
    }
}

// MARK: - アプリの画面・同期につなぐ

extension SecretaryPageImageEnvironment {
    /// アプリの本物。
    static let app = SecretaryPageImageEnvironment(
        openPage: { SecretaryOpenPage.current() },
        isLocked: { NoteLock.shared.needsUnlock($0) },
        render: { request in
            guard let store = AppServices.shared?.store else { return nil }
            let renderer = SecretaryPageImageRenderer(imageDirectory: store.images.directory,
                                                      pdfURL: store.pdfURL(noteID: request.noteID),
                                                      pageMapURL: store.pageMapURL(noteID: request.noteID))
            return await Task.detached(priority: .userInitiated) {
                autoreleasepool { renderer.image(request) }
            }.value
        },
        shelf: .app
    )
}

extension SecretaryOpenPage {
    /// いちばん前のウインドウで開いているノート。そのウインドウが本棚なら、並んで見えているほかのウインドウを見る
    /// （裏に隠れたウインドウのノートは「開いている」と言わない）。編集画面の中身は読むだけで、変えない。
    @MainActor
    static func current() -> SecretaryOpenPage? {
        let router = NotesWindowRouter.shared
        let front = router.activeSplit()
        let visible = router.windows.filter { split in
            let state = split.viewIfLoaded?.window?.windowScene?.activationState
            return state == .foregroundActive || state == .foregroundInactive
        }
        let ordered = visible.filter { $0 === front } + visible.filter { $0 !== front }
        guard let editor = ordered.lazy.compactMap({ $0.openEditor }).first else { return nil }
        return SecretaryOpenPage(document: editor.document, pageIndex: editor.currentPageIndex,
                                 revealedStickers: editor.mostVisiblePage()?.revealedStickerIDs ?? [])
    }
}

extension SecretaryPageImageShelf {
    /// アプリの本物（同期と同じ通り道で、家のサーバーの blobs に置く）。
    static let app = makeForApp()

    private static func makeForApp() -> SecretaryPageImageShelf {
        let shelf = SecretaryPageImageShelf(
            upload: { key, data in
                guard let engine = AppServices.shared?.sync.engine else { return false }
                return await engine.uploadBlob(key, data)
            },
            remove: { key in
                guard let engine = AppServices.shared?.sync.engine else { return false }
                await engine.removeBlob(key)
                let remains = await engine.isBlobOnServer(key)
                return !remains
            }
        )
        shelf.onPut = { SecretaryPageImageBackground.shared.watch() }
        return shelf
    }
}

/// アプリが裏へ回ったら、置いた絵を（受け取る間を少しだけ待ってから）消す。
/// 裏ではタイマーが止まり、時間が来ても消せないことがあるため。
@MainActor
private final class SecretaryPageImageBackground {
    static let shared = SecretaryPageImageBackground()
    /// 裏へ回ってから消すまでの秒数（iOS がくれる時間は 30 秒ほど）。
    private static let grace: UInt64 = 15
    private var observer: NSObjectProtocol?
    private var task = UIBackgroundTaskIdentifier.invalid

    func watch() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.didEnterBackground() }
        }
    }

    private func didEnterBackground() {
        let shelf = SecretaryPageImageShelf.app
        guard !shelf.pending.isEmpty, task == .invalid else { return }
        task = UIApplication.shared.beginBackgroundTask(withName: "duet-page-image") { [weak self] in
            MainActor.assumeIsolated { self?.finish() }
        }
        Task {
            try? await Task.sleep(nanoseconds: Self.grace * 1_000_000_000)
            await shelf.sweep(all: true)
            finish()
        }
    }

    private func finish() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}
