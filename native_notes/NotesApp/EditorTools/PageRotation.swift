import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// ページを時計回りに90°回す（今のアプリの DocumentController.rotatePageAt と同じ）。
// 背景の画像も回した画像に替え、書き込み・暗記マーカー・テキスト・画像・あとで質問も一緒に回す。
// テンプレートの印と「元のページ」は外す（回した画像が新しい背景になる。今のアプリと同じ）。
// PDF の背景のページは、背景を回せないので回さない（呼ぶ側で止める）。

enum PageRotation {
    /// ページを時計回りに90°回した形。`newImageKey` は回した背景の画像（背景が無ければ nil）。
    static func rotatedClockwise(_ source: StudyPage, newImageKey: String?) -> StudyPage {
        var page = source
        let h = CGFloat(source.imageHeight)
        func turn(_ p: CGPoint) -> CGPoint { CGPoint(x: h - p.y, y: p.x) }
        func turnRect(_ r: CGRect) -> CGRect { CGRect(x: h - r.maxY, y: r.minX, width: r.height, height: r.width) }
        func turnCentered(_ r: CGRect) -> CGRect {
            let c = turn(CGPoint(x: r.midX, y: r.midY))
            return CGRect(x: c.x - r.width / 2, y: c.y - r.height / 2, width: r.width, height: r.height)
        }

        page.imageWidth = source.imageHeight
        page.imageHeight = source.imageWidth
        if let newImageKey { page.imageKey = newImageKey }
        page.extra.removeValue(forKey: "originalImageKey")
        page.extra.removeValue(forKey: "backgroundTemplate")

        page.strokes = source.strokes.map { stroke in
            var s = stroke
            s.points = stroke.points.map(turn)
            // ペンの向き（万年筆・鉛筆の傾き）も一緒に時計回りに90°回す。
            s.pointDetail = stroke.pointDetail?.rotated(by: .pi / 2)
            return s
        }
        page.stickers = source.stickers.map { sticker in
            var s = sticker
            let oldOrigin = sticker.rect.origin
            s.rect = turnRect(sticker.rect)
            let newOrigin = s.rect.origin
            s.mask = sticker.mask?.map { p in
                let turned = turn(CGPoint(x: p.x + oldOrigin.x, y: p.y + oldOrigin.y))
                return CGPoint(x: turned.x - newOrigin.x, y: turned.y - newOrigin.y)
            }
            return s
        }
        // テキストと画像は、箱そのものも一緒に回す（枠だけ回すと縦横が入れ替わって歪む）。
        page.textNotes = source.textNotes.map { note in
            var n = note
            n.rect = turnCentered(note.rect)
            n.rotation = (note.rotation + 90).truncatingRemainder(dividingBy: 360)
            return n
        }
        page.imageNotes = source.imageNotes.map { note in
            var n = note
            n.rect = turnCentered(note.rect)
            n.rotation = (note.rotation + 90).truncatingRemainder(dividingBy: 360)
            return n
        }
        if source.extra["questions"] != nil {
            page.questionMarkers = source.questionMarkers.map { marker in
                var m = marker
                m.rect = turnRect(marker.rect)
                return m
            }
        }
        return page
    }

    /// 背景の画像のファイルを時計回りに90°回して、新しいキーで書く（裏のキューで呼ぶ）。読めなければ nil。
    nonisolated static func writeRotatedImage(key: String, in directory: URL) -> String? {
        guard !key.isEmpty, key == URL(fileURLWithPath: key).lastPathComponent else { return nil }
        let url = directory.appendingPathComponent(key)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let rotated = rotateClockwise(image) else { return nil }
        let isPNG = key.lowercased().hasSuffix(".png")
        let type: UTType = isPNG ? .png : .jpeg
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil) else { return nil }
        let options: CFDictionary? = isPNG ? nil : [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary
        CGImageDestinationAddImage(dest, rotated, options)
        guard CGImageDestinationFinalize(dest) else { return nil }
        let newKey = NoteID.make() + (isPNG ? ".png" : ".jpg")
        do {
            try (out as Data).write(to: directory.appendingPathComponent(newKey), options: .atomic)
        } catch {
            return nil
        }
        return newKey
    }

    /// 画像を時計回りに90°回す。
    nonisolated static func rotateClockwise(_ image: CGImage) -> CGImage? {
        let w = image.width, h = image.height
        guard w > 0, h > 0 else { return nil }
        let space = image.colorSpace ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: h, height: w, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space.model == .rgb ? space : CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // CGContext は y が上向き。新しい絵（幅 h・高さ w）に、時計回りに回して描く。
        context.translateBy(x: 0, y: CGFloat(w))
        context.rotate(by: -.pi / 2)
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return context.makeImage()
    }
}

// MARK: - ナイト表示

/// ナイト表示（ページの明るさを反転して暗く見せる。この端末だけで覚える。今のアプリの nightContent）。
enum NightViewSettings {
    static let key = "notes.editor.nightView"
    static let didChange = Notification.Name("NightViewSettings.didChange")

    static func isOn(_ defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: key)
    }

    static func set(_ on: Bool, _ defaults: UserDefaults = .standard) {
        defaults.set(on, forKey: key)
        NotificationCenter.default.post(name: didChange, object: nil)
    }
}
