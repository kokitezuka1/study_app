import CoreText
import UIKit

/// 端末の書体の字を、ペンの線（ExplainGlyph）にする。一度作った字は覚えておく。
@MainActor
enum ExplainGlyphs {
    private static var cache: [String: ExplainGlyph?] = [:]
    /// 字を絵にする時の、字の大きさ（ます目）。
    private static let em = 96

    static func glyph(_ character: Character, handwritten: Bool) -> ExplainGlyph? {
        let key = "\(handwritten ? "h" : "p")\(character)"
        if let known = cache[key] { return known }
        let made = make(character, handwritten: handwritten)
        cache[key] = made
        return made
    }

    /// 手書き風の書体（端末にある順）。
    static func font(size: CGFloat, handwritten: Bool) -> UIFont {
        if handwritten {
            for name in ["Klee-Medium", "KleeOne-Regular", "HiraMaruProN-W4"] {
                if let font = UIFont(name: name, size: size) { return font }
            }
        }
        return .systemFont(ofSize: size, weight: .regular)
    }

    private static func make(_ character: Character, handwritten: Bool) -> ExplainGlyph? {
        let size = CGFloat(em)
        let string = NSAttributedString(string: String(character), attributes: [.font: font(size: size, handwritten: handwritten)])
        let line = CTLineCreateWithAttributedString(string)
        let advance = Double(CTLineGetTypographicBounds(line, nil, nil, nil)) / Double(em)
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun] else { return nil }
        for run in runs {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            guard let value = attributes[kCTFontAttributeName as String] else { return nil }
            // CTRun の書体の属性は、いつも CTFont（代わりの書体に替わった字もここで分かる）。
            // 色の付いた絵文字は、線にできない。書体の無い字は「?」の箱になるので使わない。
            let font = value as! CTFont
            // （1 << 13 は kCTFontTraitColorGlyphs）
            if CTFontGetSymbolicTraits(font).rawValue & (1 << 13) != 0 { return nil }
            if (CTFontCopyPostScriptName(font) as String).hasPrefix("LastResort") { return nil }
        }
        // 上下左右に余白を取った白黒の絵。ベースラインは上から 1.25 字の所。
        let width = em * 2, height = em * 2, left = em / 2, base = Int(Double(em) * 1.25)
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                                          space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.setFillColor(gray: 1, alpha: 1)
            // CGContext は下が原点（絵の並びは上の行から）。
            for run in runs {
                let font = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName as String] as! CTFont
                let count = CTRunGetGlyphCount(run)
                var glyphs = [CGGlyph](repeating: 0, count: count)
                var positions = [CGPoint](repeating: .zero, count: count)
                CTRunGetGlyphs(run, CFRange(location: 0, length: 0), &glyphs)
                CTRunGetPositions(run, CFRange(location: 0, length: 0), &positions)
                for (glyph, position) in zip(glyphs, positions) {
                    guard let path = CTFontCreatePathForGlyph(font, glyph, nil) else { continue }
                    var move = CGAffineTransform(translationX: CGFloat(left) + position.x, y: CGFloat(height - base) + position.y)
                    guard let placed = path.copy(using: &move) else { continue }
                    context.addPath(placed)
                    context.fillPath()
                }
            }
            return true
        }
        guard drawn else { return nil }
        let lines = ExplainLetters.centerlines(ExplainBitmap(width: width, height: height, on: pixels.map { $0 > 110 }))
        guard !lines.isEmpty else { return nil }
        let k = 1 / Double(em)
        return ExplainGlyph(strokes: lines.map { $0.map { CGPoint(x: (Double($0.x) - Double(left)) * k, y: (Double($0.y) - Double(base)) * k) } },
                            advance: advance)
    }
}
