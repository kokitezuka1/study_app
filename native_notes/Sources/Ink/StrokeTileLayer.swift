import Foundation
import QuartzCore
import CoreGraphics

/// タイル描画に渡す、1ページぶんの線の写し。
/// タイルは裏のスレッドで並行して描かれるので、鍵をかけて読み書きする。
final class PageInkSnapshot: @unchecked Sendable {
  private let lock = NSLock()
  private var strokes: [RenderedStroke] = []
  /// ページ座標 1 あたりの、レイヤー座標(pt)。
  private var pageScale: CGFloat = 1

  func update(strokes: [RenderedStroke], pageScale: CGFloat) {
    lock.lock()
    self.strokes = strokes
    self.pageScale = pageScale
    lock.unlock()
  }

  func read() -> (strokes: [RenderedStroke], pageScale: CGFloat) {
    lock.lock()
    defer { lock.unlock() }
    return (strokes, pageScale)
  }
}

/// 書き終わった線を描くレイヤー。CATiledLayer なので、
/// - 見えているタイルだけを描く(画面の外のページ・部分は描かない)
/// - 拡大すると、その倍率に合った細かさのタイルを描き直す(拡大してもぼやけない)
/// - 線を足した・消したときは、その線の範囲のタイルだけを描き直す
///
/// UIView の draw(_:) は Swift 6 では MainActor 扱いで、裏スレッドから呼ばれると止まるため、
/// CALayer の draw(in:) で描く。
final class StrokeTileLayer: CATiledLayer {
  let snapshot: PageInkSnapshot

  override class func fadeDuration() -> CFTimeInterval { 0 }

  override init() {
    snapshot = PageInkSnapshot()
    super.init()
    configure()
  }

  override init(layer: Any) {
    snapshot = (layer as? StrokeTileLayer)?.snapshot ?? PageInkSnapshot()
    super.init(layer: layer)
  }

  required init?(coder: NSCoder) {
    snapshot = PageInkSnapshot()
    super.init(coder: coder)
    configure()
  }

  private func configure() {
    // 0.5倍〜8倍の段を用意する(拡大は最大5倍)。
    levelsOfDetail = 5
    levelsOfDetailBias = 3
    tileSize = CGSize(width: 512, height: 512)
    isOpaque = true
    backgroundColor = CGColor(gray: 1, alpha: 1)
  }

  override func draw(in ctx: CGContext) {
    let tile = ctx.boundingBoxOfClipPath
    ctx.setFillColor(CGColor(gray: 1, alpha: 1))
    ctx.fill(tile)
    let (strokes, pageScale) = snapshot.read()
    guard !strokes.isEmpty, pageScale > 0 else { return }
    let pageTile = CGRect(
      x: tile.minX / pageScale, y: tile.minY / pageScale,
      width: tile.width / pageScale, height: tile.height / pageScale)
    ctx.saveGState()
    ctx.scaleBy(x: pageScale, y: pageScale)
    ctx.setShouldAntialias(true)
    // マーカーを先に、ペンを後に。タイルにかかる線だけを描く。
    StrokeRenderer.draw(strokes, in: ctx, clip: pageTile)
    ctx.restoreGState()
  }
}
