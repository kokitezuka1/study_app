import CoreGraphics
import QuartzCore
import UIKit

/// 拡大した時に、PDF の背景（ページ全体の画像）の上へ重ねる細かいタイル。
///
/// ページの絵の背景（`PageCanvasView.backgroundView`）の中に置くので、背景を隠す（元ページの層を隠す・外す）と一緒に隠れる。
/// 背景の枠いっぱいに広がり、ページの枠が変わる（拡大が止まって並べ直す）と、出しているタイルも同じ割合で動く。
/// 新しい段のタイルが見えている所に全部そろうまで、前の段のタイルを下に残す（ちらつかない）。
@MainActor
final class PDFTileView: UIView {
    let pdfPageIndex: Int
    let pageSize: PDFPageSize
    let renderer: PDFTileRenderer
    /// 描く頼みの持ち主（絵ごとに別）。
    private let owner = UUID().uuidString
    /// いまの段（まだ決めていなければ nil）。
    private(set) var level: Double?
    private var tileLayers: [PDFTile: CALayer] = [:]
    /// いまの段で見えている所のタイル。
    private var wanted: Set<PDFTile> = []
    /// 見えている所（PDF の点）。
    private var visiblePoints: CGRect = .null

    init(pdfPageIndex: Int, pageSize: PDFPageSize, renderer: PDFTileRenderer) {
        self.pdfPageIndex = pdfPageIndex
        self.pageSize = pageSize
        self.renderer = renderer
        super.init(frame: .zero)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        NotificationCenter.default.addObserver(
            self, selector: #selector(handleMemoryWarning),
            name: UIApplication.didReceiveMemoryWarningNotification, object: nil
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) は使わない")
    }

    /// 出しているタイルの数（テスト用）。
    var shownTileCount: Int { tileLayers.count }
    /// 出しているタイル（テスト用）。
    var shownTiles: Set<PDFTile> { Set(tileLayers.keys) }

    /// 見えている所（この絵の座標）といまの段で、出すタイルを決める。
    /// 覚えているタイルはすぐ出し、無いものは `rendersMissing` の時だけ裏で描く（拡大の途中は描かない）。
    func update(visible: CGRect, level: Double, rendersMissing: Bool = true) {
        guard bounds.width > 0, bounds.height > 0 else { return }
        let kx = CGFloat(pageSize.width) / bounds.width
        let ky = CGFloat(pageSize.height) / bounds.height
        let points = visible.isNull
            ? CGRect.null
            : CGRect(x: visible.minX * kx, y: visible.minY * ky, width: visible.width * kx, height: visible.height * ky)
        let tiles = PDFTileGeometry.tiles(visible: points, pageSize: pageSize, level: level)
        self.level = level
        visiblePoints = points
        wanted = Set(tiles)
        var missing: [PDFTile] = []
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for tile in tiles where tileLayers[tile] == nil {
            if let cached = renderer.cachedTile(pdfPageIndex: pdfPageIndex, tile: tile) {
                addLayer(for: tile, image: cached.image)
            } else {
                missing.append(tile)
            }
        }
        restack()
        prune()
        CATransaction.commit()
        guard rendersMissing else { return }
        renderer.request(owner: owner, pdfPageIndex: pdfPageIndex, pageSize: pageSize, tiles: missing) { [weak self] tile, rendered in
            self?.didRender(tile, rendered: rendered)
        }
    }

    /// タイルを全部外し、描く頼みも取りやめる。
    func clear() {
        renderer.cancel(owner: owner)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in tileLayers.values {
            layer.removeFromSuperlayer()
        }
        CATransaction.commit()
        tileLayers = [:]
        wanted = []
        level = nil
        visiblePoints = .null
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (tile, layer) in tileLayers {
            layer.frame = frame(for: tile)
        }
        CATransaction.commit()
    }

    // MARK: 中

    private func didRender(_ tile: PDFTile, rendered: RenderedBackground) {
        // もう要らない（スクロール・拡大で外れた）タイルは出さない（描いた画像は renderer が覚えている）。
        guard wanted.contains(tile), tileLayers[tile] == nil else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        addLayer(for: tile, image: rendered.image)
        restack()
        prune()
        CATransaction.commit()
    }

    private func addLayer(for tile: PDFTile, image: CGImage) {
        let tileLayer = CALayer()
        tileLayer.contents = image
        tileLayer.isOpaque = true
        tileLayer.frame = frame(for: tile)
        layer.addSublayer(tileLayer)
        tileLayers[tile] = tileLayer
    }

    /// いまの段のタイルをいちばん上に。前の段は、細かいものほど上。
    private func restack() {
        for (tile, tileLayer) in tileLayers {
            tileLayer.zPosition = tile.level == level ? 1000 : CGFloat(tile.level)
        }
    }

    /// 要らなくなったタイルを外す。
    private func prune() {
        guard let level else { return }
        let keep = PDFTileGeometry.tilesToKeep(
            shown: Set(tileLayers.keys), wanted: wanted, level: level, visible: visiblePoints, pageSize: pageSize
        )
        for (tile, tileLayer) in tileLayers where !keep.contains(tile) {
            tileLayer.removeFromSuperlayer()
            tileLayers[tile] = nil
        }
    }

    /// タイルの枠（この絵の座標）。隣どうしの境目は同じ計算で出すので、すき間ができない。
    private func frame(for tile: PDFTile) -> CGRect {
        guard pageSize.width > 0, pageSize.height > 0 else { return .zero }
        let rect = PDFTileGeometry.rect(of: tile, pageSize: pageSize)
        let kx = bounds.width / CGFloat(pageSize.width)
        let ky = bounds.height / CGFloat(pageSize.height)
        let minX = rect.minX * kx
        let minY = rect.minY * ky
        return CGRect(x: minX, y: minY, width: rect.maxX * kx - minX, height: rect.maxY * ky - minY)
    }

    /// メモリが足りない時: 見えている所の外のタイル（前の段の残りなど）を外す。
    @objc private func handleMemoryWarning() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (tile, tileLayer) in tileLayers where !wanted.contains(tile) {
            tileLayer.removeFromSuperlayer()
            tileLayers[tile] = nil
        }
        CATransaction.commit()
    }
}

extension PageCanvasView {
    /// 重ねている PDF のタイル（無ければ nil）。
    var pdfTileView: PDFTileView? {
        backgroundView.subviews.lazy.compactMap { $0 as? PDFTileView }.first
    }

    /// PDF のタイルを重ねる絵を、背景の上に置く。
    func installPDFTiles(pdfPageIndex: Int, pageSize: PDFPageSize, renderer: PDFTileRenderer) -> PDFTileView {
        let view = PDFTileView(pdfPageIndex: pdfPageIndex, pageSize: pageSize, renderer: renderer)
        view.frame = backgroundView.bounds
        backgroundView.addSubview(view)
        return view
    }

    /// PDF のタイルを外す（見えなくなった・下の画像で足りる時）。
    func removePDFTiles() {
        guard let view = pdfTileView else { return }
        view.clear()
        view.removeFromSuperview()
    }
}
