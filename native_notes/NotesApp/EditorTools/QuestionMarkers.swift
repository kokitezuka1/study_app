import UIKit

// あとで質問（質問マーカー）。今のアプリの models.dart の QuestionMarker と同じ形で、ページの `questions` に持つ
// （{id, rect: [左, 上, 幅, 高さ], q, resolved, created}）。
// 付けたマーカーは「授業でわからなかったこと」（ClassQuestionStore）にも同じ id で記録する。
// 翌朝の予定づくりで振り返りのタスクになり、予定の画面や AI の画面からも見える。

/// 質問マーカー1つ（画像座標）。
struct QuestionMarker: Equatable, Identifiable, Sendable {
    var id: String
    var rect: CGRect
    /// わからないこと（空でもよい）。
    var question: String = ""
    var resolved = false
    var createdAt: Date = Date()

    init(id: String = NoteID.make(), rect: CGRect, question: String = "", resolved: Bool = false, createdAt: Date = Date()) {
        self.id = id
        self.rect = rect
        self.question = question
        self.resolved = resolved
        self.createdAt = createdAt
    }

    init?(json: FlutterJSON) {
        guard case .object(let o) = json, case .string(let id)? = o["id"], !id.isEmpty,
              case .array(let r)? = o["rect"], r.count == 4 else { return nil }
        var numbers: [Double] = []
        for value in r {
            guard case .number(let n) = value else { return nil }
            numbers.append(n)
        }
        self.id = id
        rect = CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
        if case .string(let q)? = o["q"] { question = q }
        if case .bool(let b)? = o["resolved"] { resolved = b }
        if case .string(let text)? = o["created"], let date = NoteJSON.parseDate(text) {
            createdAt = date
        }
    }

    var json: FlutterJSON {
        .object([
            "id": .string(id),
            "rect": .array([rect.minX, rect.minY, rect.width, rect.height].map { FlutterJSON.number(roundedTwoDecimals(Double($0))) }),
            "q": .string(question),
            "resolved": .bool(resolved),
            "created": .string(NoteJSON.formatUTC(createdAt)),
        ])
    }

    /// 授業でわからなかったことに記録する文（空なら「（ページ N の質問）」）。
    func classQuestionText(pageIndex: Int) -> String {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "（ページ \(pageIndex + 1) の質問）" : text
    }
}

extension StudyPage {
    /// あとで質問のマーカー（今のアプリの `questions`）。読めない項目は飛ばす。
    var questionMarkers: [QuestionMarker] {
        get {
            guard case .array(let items)? = extra["questions"] else { return [] }
            return items.compactMap(QuestionMarker.init(json:))
        }
        set {
            extra["questions"] = .array(newValue.map(\.json))
        }
    }
}

enum QuestionMarkerGeometry {
    /// タップだけで付けた時の大きさ（ページの幅に対する割合）。
    static let tapWidthRatio: CGFloat = 0.2
    static let tapHeightRatio: CGFloat = 0.06
    /// 囲んだ枠がこれより小さければ、タップとして扱う（ページの幅に対する割合）。
    static let minimumRatio: CGFloat = 0.02

    /// ドラッグの2点から枠を作る。小さすぎればタップした所を中心にした既定の大きさ。ページの中に収める。
    static func rect(from start: CGPoint, to end: CGPoint, pageSize: CGSize) -> CGRect {
        let minimum = pageSize.width * minimumRatio
        var rect = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
        if rect.width < minimum || rect.height < minimum {
            let w = pageSize.width * tapWidthRatio
            let h = pageSize.width * tapHeightRatio
            rect = CGRect(x: end.x - w / 2, y: end.y - h / 2, width: w, height: h)
        }
        let x = min(max(rect.minX, 0), max(0, pageSize.width - rect.width))
        let y = min(max(rect.minY, 0), max(0, pageSize.height - rect.height))
        return CGRect(x: x, y: y, width: min(rect.width, pageSize.width), height: min(rect.height, pageSize.height))
    }

    /// 点（画像座標）にある一番手前のマーカー（右上の丸の印も含む）。
    static func marker(at point: CGPoint, in markers: [QuestionMarker], badgeRadius: CGFloat) -> QuestionMarker? {
        markers.last { marker in
            if marker.rect.contains(point) { return true }
            let badge = CGPoint(x: marker.rect.maxX, y: marker.rect.minY)
            return hypot(badge.x - point.x, badge.y - point.y) <= badgeRadius
        }
    }
}

/// ページの上の飾り（ナイト表示の覆いと、あとで質問のマーカー）。ページの枠の中の一番上に置く。触れない。
@MainActor
final class PageDecorationView: UIView {
    /// ナイト表示（下の絵の明るさを反転する。白を差の合成で重ねる）。
    private let nightLayer = CALayer()
    private var markerLayers: [CALayer] = []
    private var markers: [QuestionMarker] = []
    private var imageSize: CGSize = CGSize(width: 1, height: 1)
    private var emphasized = false

    var isNight = false {
        didSet {
            guard isNight != oldValue else { return }
            nightLayer.isHidden = !isNight
        }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        nightLayer.backgroundColor = UIColor.white.cgColor
        nightLayer.compositingFilter = "differenceBlendMode"
        nightLayer.isHidden = true
        layer.addSublayer(nightLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    func setMarkers(_ markers: [QuestionMarker], imageSize: CGSize, emphasized: Bool) {
        guard markers != self.markers || imageSize != self.imageSize || emphasized != self.emphasized else { return }
        self.markers = markers
        self.imageSize = imageSize
        self.emphasized = emphasized
        rebuildMarkers()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        nightLayer.frame = bounds
        CATransaction.commit()
        rebuildMarkers()
    }

    private func rebuildMarkers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        markerLayers.forEach { $0.removeFromSuperlayer() }
        markerLayers = []
        accessibilityElements = nil
        guard bounds.width > 0, imageSize.width > 0 else { return }
        let k = bounds.width / imageSize.width
        var elements: [UIAccessibilityElement] = []
        for marker in markers {
            let r = CGRect(x: marker.rect.minX * k, y: marker.rect.minY * k, width: marker.rect.width * k, height: marker.rect.height * k)
            let color: UIColor = marker.resolved ? .systemGreen : .systemOrange
            let box = CAShapeLayer()
            box.path = UIBezierPath(roundedRect: r, cornerRadius: 6).cgPath
            box.fillColor = color.withAlphaComponent(emphasized ? 0.18 : 0.08).cgColor
            box.strokeColor = color.cgColor
            box.lineWidth = emphasized ? 2.5 : 1.5
            layer.addSublayer(box)
            markerLayers.append(box)

            // 右上の丸い印（? か ✓）。
            let size: CGFloat = 24
            let badge = CALayer()
            badge.frame = CGRect(x: r.maxX - size / 2, y: r.minY - size / 2, width: size, height: size)
            badge.cornerRadius = size / 2
            badge.backgroundColor = color.cgColor
            let symbol = UIImage(systemName: marker.resolved ? "checkmark" : "questionmark",
                                 withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .bold))?
                .withTintColor(.white, renderingMode: .alwaysOriginal)
            if let symbol {
                let icon = CALayer()
                let format = UIGraphicsImageRendererFormat.preferred()
                let renderer = UIGraphicsImageRenderer(size: symbol.size, format: format)
                icon.contents = renderer.image { _ in symbol.draw(at: .zero) }.cgImage
                icon.contentsGravity = .center
                icon.contentsScale = format.scale
                icon.frame = badge.bounds
                badge.addSublayer(icon)
            }
            layer.addSublayer(badge)
            markerLayers.append(badge)

            let element = UIAccessibilityElement(accessibilityContainer: self)
            element.accessibilityFrameInContainerSpace = r
            element.accessibilityLabel = marker.resolved ? "解決した質問" : "あとで質問"
            element.accessibilityValue = marker.question
            element.accessibilityIdentifier = "questionMarker"
            elements.append(element)
        }
        accessibilityElements = elements
    }
}
