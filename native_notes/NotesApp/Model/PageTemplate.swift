import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// ページの背景テンプレート（白紙・横罫・縦罫・方眼・ドット方眼）と、ページの背景画像。
//
// 今のアプリ（notebook_template.dart / import_service.dart の notebookPageBytes）と同じく、
// テンプレートは「背景の画像（PNG）」として作り、ページの `img` に入れる。
// どのテンプレートかは `backgroundTemplate`（種類の名前）と `backgroundSpacingMm`、
// 差し替える前の画像は `originalImageKey` に書く（今のアプリと同じキー）。

/// テンプレートの種類。名前（rawValue）は今のアプリの NotebookPageStyle.name と同じ。
enum PageTemplateStyle: String, CaseIterable, Sendable {
    case blank
    case horizontalLines
    case verticalLines
    case grid
    case dotGrid

    var label: String {
        switch self {
        case .blank: "白紙"
        case .horizontalLines: "横罫"
        case .verticalLines: "縦罫"
        case .grid: "方眼"
        case .dotGrid: "ドット方眼"
        }
    }

    var symbolName: String {
        switch self {
        case .blank: "doc"
        case .horizontalLines: "line.3.horizontal"
        case .verticalLines: "line.3.horizontal.decrease"
        case .grid: "squareshape.split.3x3"
        case .dotGrid: "circle.grid.3x3"
        }
    }
}

/// 紙の色。値は今のアプリの NotebookPaper と同じ（ARGB）。
enum PagePaper: String, CaseIterable, Sendable {
    case white
    case yellow
    case dark

    var label: String {
        switch self {
        case .white: "白"
        case .yellow: "黄"
        case .dark: "黒"
        }
    }

    var background: Int {
        switch self {
        case .white: 0xFFFF_FFFF
        case .yellow: 0xFFFB_F4D2
        case .dark: 0xFF1C_1C1E
        }
    }

    var line: Int {
        switch self {
        case .white: 0xFFD6_DFEA
        case .yellow: 0xFFE3_D9A8
        case .dark: 0xFF3A_3A3F
        }
    }

    var dot: Int {
        switch self {
        case .white: 0xFFB8_C5D5
        case .yellow: 0xFFCF_C48C
        case .dark: 0xFF55_555B
        }
    }
}

/// 新しいページに使うテンプレート（次に開いたときも同じものを使う）。
struct PageTemplate: Equatable, Sendable {
    static let spacingChoices: [(label: String, mm: Double)] = [("細かい", 5), ("ふつう", 8), ("広い", 12)]
    static let defaultsKey = "notes.pageTemplate.v1"

    var style: PageTemplateStyle = .blank
    var paper: PagePaper = .white
    /// 線または点の間隔（A4の実寸のつもりの mm。4〜20）。
    var spacingMm: Double = 8

    /// 白い白紙は画像を作らない（今の白紙ページと同じく img は空）。
    var needsImage: Bool { !(style == .blank && paper == .white) }

    static func load(_ defaults: UserDefaults = .standard, key: String = PageTemplate.defaultsKey) -> PageTemplate {
        guard let dict = defaults.dictionary(forKey: key) else { return PageTemplate() }
        var t = PageTemplate()
        if let s = dict["style"] as? String, let style = PageTemplateStyle(rawValue: s) { t.style = style }
        if let p = dict["paper"] as? String, let paper = PagePaper(rawValue: p) { t.paper = paper }
        if let mm = dict["spacing"] as? Double { t.spacingMm = min(max(mm, 4), 20) }
        return t
    }

    func save(_ defaults: UserDefaults = .standard, key: String = PageTemplate.defaultsKey) {
        defaults.set(["style": style.rawValue, "paper": paper.rawValue, "spacing": spacingMm], forKey: key)
    }
}

/// テンプレートの絵を作る（今のアプリの notebookPageBytes と同じ描き方）。
enum PageTemplateRenderer {
    /// テンプレートを描いた画像。大きさはページの画像ピクセル（320〜4096 に丸める）。
    static func image(_ template: PageTemplate, width: Double, height: Double) -> CGImage? {
        let w = Int(min(max(width.rounded(), 320), 4096))
        let h = Int(min(max(height.rounded(), 320), 4096))
        guard let context = CGContext(
            data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        // CGContext は左下が原点。上から描くので、上下を返す。
        context.translateBy(x: 0, y: CGFloat(h))
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(color(template.paper.background))
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))

        let spacing = CGFloat(min(max(template.spacingMm, 4), 20) * Double(w) / 210)
        context.setStrokeColor(color(template.paper.line))
        context.setLineWidth(1.5)
        func horizontal() {
            var y = spacing
            while y < CGFloat(h) {
                context.move(to: CGPoint(x: 0, y: y))
                context.addLine(to: CGPoint(x: CGFloat(w), y: y))
                y += spacing
            }
            context.strokePath()
        }
        func vertical() {
            var x = spacing
            while x < CGFloat(w) {
                context.move(to: CGPoint(x: x, y: 0))
                context.addLine(to: CGPoint(x: x, y: CGFloat(h)))
                x += spacing
            }
            context.strokePath()
        }
        switch template.style {
        case .blank:
            break
        case .horizontalLines:
            horizontal()
        case .verticalLines:
            vertical()
        case .grid:
            horizontal()
            vertical()
        case .dotGrid:
            context.setFillColor(color(template.paper.dot))
            var y = spacing
            while y < CGFloat(h) {
                var x = spacing
                while x < CGFloat(w) {
                    context.fillEllipse(in: CGRect(x: x - 2.2, y: y - 2.2, width: 4.4, height: 4.4))
                    x += spacing
                }
                y += spacing
            }
        }
        return context.makeImage()
    }

    /// テンプレートの PNG を `directory` に書き、キー（ファイル名）を返す。
    nonisolated static func write(_ template: PageTemplate, width: Double, height: Double, into directory: URL) -> String? {
        guard let image = image(template, width: width, height: height) else { return nil }
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        let key = NoteID.make() + ".png"
        do {
            try (out as Data).write(to: directory.appendingPathComponent(key), options: .atomic)
        } catch {
            return nil
        }
        return key
    }

    private static func color(_ argb: Int) -> CGColor {
        let c = ARGB.components(argb)
        return CGColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: c.alpha)
    }
}

extension StudyPage {
    /// テンプレートの種類（今のアプリの backgroundTemplate）。テンプレートでなければ nil。
    var templateStyle: PageTemplateStyle? {
        guard case .string(let name)? = extra["backgroundTemplate"] else { return nil }
        return PageTemplateStyle(rawValue: name)
    }

    /// テンプレートへ替える前の画像（元のプリントなど）。あれば「元のページに戻す」ができる。
    /// PDF から作ったページ（img が空）は空文字で持つ（戻すと PDF の背景がまた出る）。
    var originalImageKey: String? {
        guard case .string(let key)? = extra["originalImageKey"] else { return nil }
        return key
    }

    /// テンプレートの背景を使っているか（PDF の背景より前に出す）。
    var usesTemplate: Bool { templateStyle != nil }

    /// 背景をテンプレートの画像に替える。前の画像は originalImageKey に残す（最初の1回だけ）。
    /// 白紙（img が空）のページは戻す先が無いので残さない。ただし PDF の背景のページ（`hasPDFBackground`）は
    /// 空文字を残して、戻せるようにする。
    mutating func applyTemplate(_ template: PageTemplate, imageKey key: String, hasPDFBackground: Bool = false) {
        if originalImageKey == nil, templateStyle == nil, !imageKey.isEmpty || hasPDFBackground {
            extra["originalImageKey"] = .string(imageKey)
        }
        imageKey = key
        extra["backgroundTemplate"] = .string(template.style.rawValue)
        extra["backgroundSpacingMm"] = .number(roundedTwoDecimals(template.spacingMm))
    }

    /// 元の画像に戻す（テンプレートの印を外す）。戻せたら true。
    @discardableResult
    mutating func restoreOriginalBackground() -> Bool {
        guard let original = originalImageKey else { return false }
        imageKey = original
        extra.removeValue(forKey: "originalImageKey")
        extra.removeValue(forKey: "backgroundTemplate")
        return true
    }
}

extension StudyDocument {
    /// テンプレートのページを `index` の位置に入れる。画像のキーは先に作っておく（白い白紙なら nil）。
    @discardableResult
    mutating func insertPage(at index: Int, template: PageTemplate, imageKey: String?) -> StudyPage {
        let page = insertBlankPage(at: index)
        guard let imageKey, let at = pages.firstIndex(where: { $0.id == page.id }) else { return page }
        pages[at].applyTemplate(template, imageKey: imageKey)
        return pages[at]
    }
}

/// ページの背景画像（今のアプリのプリントの写真・テンプレート）を読む。
enum PageBackgroundImage {
    /// 背景の画像。img が空・ファイルが無いときは nil。重いので裏のキューで呼ぶ。
    nonisolated static func load(_ page: StudyPage, directory: URL, maxPixel: Int = 4096) -> CGImage? {
        let key = page.imageKey
        guard !key.isEmpty, key == URL(fileURLWithPath: key).lastPathComponent else { return nil }
        let url = directory.appendingPathComponent(key)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return ImageStore.loadThumbnail(at: url, maxPixel: maxPixel)
    }
}
