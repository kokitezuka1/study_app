import ImageIO
import PhotosUI
import UIKit
import UniformTypeIdentifiers

// 写真の切り抜き・回転を、エディタにつなぐ部品。
// - 「＋ › 写真を切り抜いて貼る」: 写真を選ぶ → 切り抜き・回転の画面 → 画素に焼き込んで貼る。
// - ページの画像の長押し「切り抜き・回転」: 切り抜きは画素に焼き込み（新しい画像のファイル）、
//   90度の回転は ImageNote.rotation に足す（今のアプリと同じく、枠の中心で回す）。

/// 裏と表の間で CGImage を運ぶ箱。
struct CGImageBox: @unchecked Sendable {
    let image: CGImage
}

/// 画像を読む・書く（切り抜きの前後）。どれも重いので裏で呼ぶ。
enum ImageCropIO {
    /// 向きを直して、長辺 maxPixel までに縮めて読む。
    static func loadImage(data: Data, maxPixel: Int = 4096) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// 透ける画像は PNG、写真は JPEG にする。
    static func encode(_ image: CGImage) -> Data? {
        let hasAlpha: Bool
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: hasAlpha = false
        default: hasAlpha = Self.hasTransparentPixels(image)
        }
        let type: UTType = hasAlpha ? .png : .jpeg
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { return nil }
        let options: CFDictionary? = hasAlpha ? nil : [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary
        CGImageDestinationAddImage(dest, image, options)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    /// 回すときに作る画像は透ける形（premultipliedLast）なので、本当に透ける画素があるかを見る
    /// （写真を PNG にして大きくしないため）。小さく描いて調べる。
    private static func hasTransparentPixels(_ image: CGImage) -> Bool {
        let side = 64
        var pixels = [UInt8](repeating: 255, count: side * side * 4)
        let found: Bool? = pixels.withUnsafeMutableBytes { buffer -> Bool? in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            context.clear(CGRect(x: 0, y: 0, width: side, height: side))
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            for i in stride(from: 3, to: buffer.count, by: 4) where buffer[i] < 250 {
                return true
            }
            return false
        }
        return found ?? true
    }

    /// 切り抜き・回転を焼き込んで、貼れるデータにする。
    static func bake(_ image: CGImage, result: ImageCropViewController.Result) -> Data? {
        guard let rendered = ImageCropGeometry.render(image, crop: result.crop, quarterTurns: result.quarterTurns) else { return nil }
        return encode(rendered)
    }
}

// MARK: - 写真を選んで切り抜いて貼る

/// 写真を選び、切り抜き・回転の画面を出して、焼き込んだ画像のデータを渡す。
@MainActor
enum PhotoCropImport {
    /// 出している写真の選択の受け手（delegate は弱い参照なので、ここで持つ）。
    private static var active: PickerSession?

    static func present(from presenter: UIViewController, completion: @escaping @MainActor (Data) -> Void) {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        let session = PickerSession { [weak presenter] data in
            guard let presenter else { return }
            cropThenDeliver(data, presenter: presenter, completion: completion)
        }
        picker.delegate = session
        active = session
        presenter.present(picker, animated: true)
    }

    fileprivate static func finish(_ session: PickerSession) {
        if active === session { active = nil }
    }

    /// 読み込んだ写真を、切り抜きの画面に出す。「完了」で焼き込んで渡す。
    static func cropThenDeliver(_ data: Data, presenter: UIViewController, completion: @escaping @MainActor (Data) -> Void) {
        Task { @MainActor [weak presenter] in
            let loaded = await Task.detached(priority: .userInitiated) {
                ImageCropIO.loadImage(data: data).map(CGImageBox.init)
            }.value
            // 写真を選ぶ画面が閉じ終わるのを待つ（閉じている途中は次の画面を出せない）。
            for _ in 0..<30 {
                guard let presenter, presenter.presentedViewController != nil else { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard let presenter else { return }
            guard let loaded else {
                PageImageAlerts.show(on: presenter, title: "画像を読めませんでした", message: "この写真は読めませんでした。")
                return
            }
            let editor = ImageCropViewController.makeSheet(image: loaded.image) { result in
                Task { @MainActor in
                    let baked = await Task.detached(priority: .userInitiated) {
                        ImageCropIO.bake(loaded.image, result: result)
                    }.value
                    if let baked { completion(baked) }
                }
            }
            presenter.present(editor, animated: true)
        }
    }
}

@MainActor
private final class PickerSession: NSObject, @preconcurrency PHPickerViewControllerDelegate {
    private let onData: @MainActor (Data) -> Void

    init(onData: @escaping @MainActor (Data) -> Void) {
        self.onData = onData
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        PhotoCropImport.finish(self)
        guard let provider = results.first?.itemProvider,
              provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else { return }
        let onData = onData
        provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
            guard let data else { return }
            Task { @MainActor in
                onData(data)
            }
        }
    }
}

enum PageImageAlerts {
    @MainActor
    static func show(on presenter: UIViewController, title: String, message: String) {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "閉じる", style: .default))
        presenter.present(alert, animated: true)
    }
}

// MARK: - ページに貼ってある画像の切り抜き・回転

extension PageCanvasView {
    /// 選んでいる画像の、切り抜き・回転の画面を出す（長押しのメニューから）。
    func editSelectedImageCrop() {
        guard let id = selectedImageID,
              let note = imageNotes.first(where: { $0.id == id }),
              let store = imageStore,
              let host = owningViewController() else { return }
        let url = store.url(for: note.imageKey)
        let directory = store.directory
        let initialTurns = ImageCropGeometry.quarterTurns(of: note.rotation)
        Task { @MainActor [weak self] in
            let loaded = await Task.detached(priority: .userInitiated) {
                ImageStore.loadThumbnail(at: url).map(CGImageBox.init)
            }.value
            guard self != nil else { return }
            guard let loaded else {
                PageImageAlerts.show(on: host, title: "画像を読めませんでした", message: "この画像のファイルが見つかりません。")
                return
            }
            let editor = ImageCropViewController.makeSheet(image: loaded.image, initialTurns: initialTurns) { [weak self] result in
                self?.applyCrop(result, initialTurns: initialTurns, to: id, image: loaded, directory: directory)
            }
            host.present(editor, animated: true)
        }
    }

    /// 切り抜き（画素に焼き込む）と回転（rotation に足す）を、その画像に当てる。元に戻せる。
    private func applyCrop(_ result: ImageCropViewController.Result, initialTurns: Int, to id: String, image: CGImageBox, directory: URL) {
        let added = result.quarterTurns - initialTurns
        if result.crop.isFull {
            guard added != 0, var note = imageNotes.first(where: { $0.id == id }) else { return }
            note.rotation = ImageGeometry.normalizedDegrees(note.rotation + Double(added) * 90)
            replaceImage(note)
            return
        }
        Task { @MainActor [weak self] in
            let imported = await Task.detached(priority: .userInitiated) { () -> ImportedImage? in
                guard let cropped = ImageCropGeometry.render(image.image, crop: result.crop, quarterTurns: 0),
                      let data = ImageCropIO.encode(cropped) else { return nil }
                return ImageStore.importImage(data, into: directory)
            }.value
            guard let self else { return }
            guard let imported, let current = self.imageNotes.first(where: { $0.id == id }) else { return }
            self.replaceImage(ImageCropGeometry.croppedNote(current, crop: result.crop, addedQuarterTurns: added, newKey: imported.key))
        }
    }

    /// 選んでいる画像を 90度 回す（delta は時計回りを正とした回数）。元に戻せる。
    func rotateSelectedImage(quarterTurns delta: Int) {
        guard let id = selectedImageID, var note = imageNotes.first(where: { $0.id == id }) else { return }
        note.rotation = ImageGeometry.normalizedDegrees(note.rotation + Double(delta) * 90)
        replaceImage(note)
    }

    /// この枠を出している画面（メニューから別の画面を出すため）。
    fileprivate func owningViewController() -> UIViewController? {
        var responder: UIResponder? = self
        while let current = responder {
            if let controller = current as? UIViewController { return controller }
            responder = current.next
        }
        return nil
    }
}
