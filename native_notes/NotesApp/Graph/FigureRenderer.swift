import UIKit

// 並べ終わった図（FigureDrawing）を、下地が透明の PNG に描く。画面に触らないので、裏のキューで呼べる。

enum FigureRenderer {
    /// 図の単位1つあたりの画素。ページを拡大してもぼやけにくい大きさ（長い辺は ImageStore の上限まで）。
    static let maxScale = 3.0

    static func png(_ drawing: FigureDrawing) -> Data? {
        let scale = min(maxScale, Double(ImageStore.maxPixel) / Double(max(drawing.size.width, drawing.size.height)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        format.preferredRange = .standard
        let pixels = CGSize(width: (drawing.size.width * scale).rounded(.down), height: (drawing.size.height * scale).rounded(.down))
        guard pixels.width >= 1, pixels.height >= 1 else { return nil }
        return UIGraphicsImageRenderer(size: pixels, format: format).pngData { renderer in
            let context = renderer.cgContext
            context.scaleBy(x: pixels.width / drawing.size.width, y: pixels.height / drawing.size.height)
            draw(drawing, in: context)
        }
    }

    /// 文字の大きさ（FigureLayout の measure）。
    static func measure(_ text: FigureText) -> CGSize {
        let size = attributed(text, color: .black).size()
        return CGSize(width: ceil(size.width), height: ceil(size.height))
    }

    private static func draw(_ drawing: FigureDrawing, in context: CGContext) {
        if let background = drawing.background {
            context.setFillColor(uiColor(background, dark: drawing.dark).cgColor)
            context.fill(CGRect(origin: .zero, size: drawing.size))
        }
        for stroke in drawing.strokes {
            guard let first = stroke.points.first else { continue }
            context.saveGState()
            // 端の線が半分に切れないよう、少しだけ外まで描く。
            if stroke.clipped { context.clip(to: drawing.plot.insetBy(dx: -2, dy: -2)) }
            let path = CGMutablePath()
            path.move(to: first)
            for p in stroke.points.dropFirst() { path.addLine(to: p) }
            if stroke.closed { path.closeSubpath() }
            if let fill = stroke.fill {
                context.setFillColor(uiColor(fill, dark: drawing.dark).withAlphaComponent(stroke.fillAlpha).cgColor)
                context.addPath(path)
                context.fillPath()
            }
            if let color = stroke.color, stroke.width > 0 {
                context.setStrokeColor(uiColor(color, dark: drawing.dark).cgColor)
                context.setLineWidth(stroke.width)
                context.setLineCap(stroke.dash ? .butt : .round)
                context.setLineJoin(.round)
                if stroke.dash { context.setLineDash(phase: 0, lengths: [7, 5]) }
                context.addPath(path)
                context.strokePath()
            }
            context.restoreGState()
        }
        for label in drawing.labels {
            attributed(label.text, color: uiColor(label.color, dark: drawing.dark)).draw(at: label.frame.origin)
        }
    }

    private static func attributed(_ text: FigureText, color: UIColor) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for run in text.runs {
            let size = run.level == 0 ? text.size : text.size * 0.68
            var attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: size, weight: text.bold ? .bold : .medium), .foregroundColor: color,
            ]
            if run.level != 0 { attributes[.baselineOffset] = text.size * (run.level > 0 ? 0.38 : -0.16) }
            out.append(NSAttributedString(string: run.text, attributes: attributes))
        }
        return out
    }

    private static func uiColor(_ color: FigureColor, dark: Bool) -> UIColor {
        let value: Int
        switch color {
        case .ink: value = dark ? 0xF2F2F2 : 0x1A1A1A
        case .rgb(let rgb): value = rgb
        }
        return UIColor(red: CGFloat(value >> 16 & 0xFF) / 255, green: CGFloat(value >> 8 & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }
}

// MARK: - 秘書の命令（figure_add）につなぐ

extension SecretaryFigureEnvironment {
    /// アプリの本物。
    static let app = SecretaryFigureEnvironment(
        measure: { FigureRenderer.measure($0) },
        png: { drawing in
            await Task.detached(priority: .userInitiated) { autoreleasepool { FigureRenderer.png(drawing) } }.value
        }
    )
}
