import CoreGraphics
import QuartzCore

/// 書き終わった線を描くタイルレイヤー。
///
/// CATiledLayer は、画面に見えているタイルだけを必要になった時に裏のスレッドで描く。
/// そのため、書いている最中に書き終わった線を全部描き直すことはなく、
/// 拡大したときも見えている範囲だけを今の倍率でくっきり描く。
/// 書いている最中の線は PageCanvasView の別のレイヤー（CAShapeLayer）で描く。
final class StrokeTileLayer: CATiledLayer, @unchecked Sendable {
    // 描画は裏のスレッドから呼ばれるため、線のリストは鍵で守る。
    private let lock = NSLock()
    private var strokes: [Stroke] = []
    private var imageSize = CGSize(width: 1, height: 1)

    override init() {
        super.init()
        tileSize = CGSize(width: 512, height: 512)
        levelsOfDetail = 1
        // 拡大したときに、より細かいタイルを用意する（最大8倍まで）。
        levelsOfDetailBias = 3
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    override class func fadeDuration() -> CFTimeInterval { 0 }

    /// 線のリストを差し替える。画面の描き直しは呼び出し側が setNeedsDisplay で頼む。
    func update(strokes: [Stroke], imageSize: CGSize) {
        lock.lock()
        self.strokes = strokes
        self.imageSize = imageSize
        lock.unlock()
    }

    override func draw(in ctx: CGContext) {
        lock.lock()
        let snapshot = strokes
        let size = imageSize
        lock.unlock()

        let pointsPerUnit = bounds.width / size.width
        guard pointsPerUnit > 0 else { return }

        // 画像座標に直した描画範囲。これに重ならない線は描かない。
        let clipInImage = ctx.boundingBoxOfClipPath
            .applying(CGAffineTransform(scaleX: 1 / pointsPerUnit, y: 1 / pointsPerUnit))

        // タイルは透明な状態で渡されるので、ページの白を先に塗る（塗らないと黒く見える）。
        ctx.saveGState()
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fill(ctx.boundingBoxOfClipPath)
        ctx.restoreGState()

        ctx.saveGState()
        ctx.scaleBy(x: pointsPerUnit, y: pointsPerUnit)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for stroke in snapshot where StrokeGeometry.bounds(of: stroke).intersects(clipInImage) {
            paint(stroke, in: ctx)
        }
        ctx.restoreGState()
    }

    /// 画像座標の線を描く（ctx は画像座標に拡大済み）。
    private func paint(_ stroke: Stroke, in ctx: CGContext) {
        let color = ARGB.components(stroke.color)
        let alpha = stroke.isMarker ? 0.35 : color.alpha
        let width = CGFloat(stroke.width)

        ctx.saveGState()
        ctx.setBlendMode(stroke.isMarker ? .multiply : .normal)
        ctx.setStrokeColor(red: color.red, green: color.green, blue: color.blue, alpha: alpha)
        ctx.setFillColor(red: color.red, green: color.green, blue: color.blue, alpha: alpha)
        ctx.setLineWidth(width)

        if let first = stroke.points.first, stroke.points.count == 1 {
            ctx.fillEllipse(in: CGRect(x: first.x - width / 2, y: first.y - width / 2, width: width, height: width))
        } else if let first = stroke.points.first {
            ctx.beginPath()
            ctx.move(to: first)
            for point in stroke.points.dropFirst() {
                ctx.addLine(to: point)
            }
            ctx.strokePath()
        }
        ctx.restoreGState()
    }
}
