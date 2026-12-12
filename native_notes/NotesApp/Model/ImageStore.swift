import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// 取り込んだ画像。キーはファイル名（拡張子つき）。
struct ImportedImage: Sendable, Equatable {
    var key: String
    var pixelWidth: Double
    var pixelHeight: Double
}

/// 貼る画像のファイル（Documents/notes/images/<キー>）。JSON には参照（キー）だけを書く。
/// 取り込み時に表示用の大きさへ縮めて持つ（長辺 maxPixel まで。大きい写真を丸ごと持たない）。
final class ImageStore: Sendable {
    /// 長辺の上限（画素）。A4の150dpiのページより少し大きい程度。
    static let maxPixel = 2048

    let directory: URL

    init(directory: URL) throws {
        self.directory = directory
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    func url(for key: String) -> URL {
        directory.appendingPathComponent(key)
    }

    /// 取り込む（縮める・書く）。画像として読めなければ nil。重い処理なので裏のキューで呼ぶ。
    nonisolated static func importImage(_ data: Data, into directory: URL, maxPixel: Int = maxPixel) -> ImportedImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int,
              w > 0, h > 0,
              let image = thumbnail(source, maxPixel: min(maxPixel, max(w, h))) else {
            return nil
        }
        let hasAlpha: Bool
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: hasAlpha = false
        default: hasAlpha = true
        }
        // 透ける画像は PNG、写真は JPEG（小さくする）。
        let type: UTType = hasAlpha ? .png : .jpeg
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else {
            return nil
        }
        let options: CFDictionary? = hasAlpha ? nil : [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary
        CGImageDestinationAddImage(dest, image, options)
        guard CGImageDestinationFinalize(dest) else { return nil }

        let key = NoteID.make() + (hasAlpha ? ".png" : ".jpg")
        do {
            try (out as Data).write(to: directory.appendingPathComponent(key), options: .atomic)
        } catch {
            return nil
        }
        return ImportedImage(key: key, pixelWidth: Double(image.width), pixelHeight: Double(image.height))
    }

    /// 表示用に読む（縮めて読む）。重い処理なので裏のキューで呼ぶ。
    nonisolated static func loadThumbnail(at url: URL, maxPixel: Int = maxPixel) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return thumbnail(source, maxPixel: maxPixel)
    }

    /// 向きを直して、長辺が maxPixel 以下の画像を作る（小さい画像は大きくしない）。
    private nonisolated static func thumbnail(_ source: CGImageSource, maxPixel: Int) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// 消す。キーはファイル名だけを受け付ける（フォルダの外は触らない）。
    func delete(keys: [String]) {
        for key in keys where key == URL(fileURLWithPath: key).lastPathComponent && !key.isEmpty {
            try? FileManager.default.removeItem(at: url(for: key))
        }
    }
}
