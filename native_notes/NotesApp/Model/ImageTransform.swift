import CoreGraphics
import Foundation

// 貼った画像の回転（ImageNote.rotation。度・時計回り・枠の中心で回す）と、切り抜きの計算。
// 今のアプリ（selection_frame.dart の FrameGeometry・image_crop_screen.dart の CropRect）と同じ考え方。
// どれも純粋な関数なので単体テストする（Tests/ImageCropTests.swift）。

extension ImageGeometry {
    /// 角度を 0〜360 未満に揃える。
    static func normalizedDegrees(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0 }
        let r = degrees.truncatingRemainder(dividingBy: 360)
        let positive = r < 0 ? r + 360 : r
        // 丸めの誤差で 359.9999… になったものは 0 にする。
        return abs(positive - 360) < 1e-9 ? 0 : positive
    }

    /// 点を、中心の周りに時計回りに degrees 度回す（y が下向きの座標。UIKit の回転と同じ向き）。
    static func rotate(_ point: CGPoint, around center: CGPoint, degrees: Double) -> CGPoint {
        guard degrees != 0 else { return point }
        let v = rotateVector(CGPoint(x: point.x - center.x, y: point.y - center.y), degrees: degrees)
        return CGPoint(x: center.x + v.x, y: center.y + v.y)
    }

    /// 向きだけの量（ずれ）を回す。
    static func rotateVector(_ v: CGPoint, degrees: Double) -> CGPoint {
        guard degrees != 0 else { return v }
        let a = CGFloat(degrees * .pi / 180)
        let c = cos(a), s = sin(a)
        return CGPoint(x: v.x * c - v.y * s, y: v.x * s + v.y * c)
    }

    /// 回した枠の中に点があるか（点を逆に回して、回す前の枠で調べる）。
    static func contains(_ rect: CGRect, rotation: Double, point: CGPoint) -> Bool {
        let local = rotate(point, around: CGPoint(x: rect.midX, y: rect.midY), degrees: -rotation)
        return rect.contains(local)
    }

    /// 回した枠の角の位置。
    static func cornerPoint(_ corner: Corner, of rect: CGRect, rotation: Double) -> CGPoint {
        rotate(corner.point(in: rect), around: CGPoint(x: rect.midX, y: rect.midY), degrees: rotation)
    }

    /// 回した枠の角のうち、点から半径以内で一番近いもの（距離は回しても変わらないので、点を逆に回して調べる）。
    static func corner(of rect: CGRect, rotation: Double, near point: CGPoint, radius: CGFloat) -> Corner? {
        let local = rotate(point, around: CGPoint(x: rect.midX, y: rect.midY), degrees: -rotation)
        return corner(of: rect, near: local, radius: radius)
    }

    /// 回した画像の角をつかんで translation だけ動かした結果（枠は回す前の形で返す）。
    /// 指のずれを画像の向きに直して大きさを変え、反対側の角が画面の上で動かないように枠をずらす。
    static func resized(_ rect: CGRect, rotation: Double, dragging corner: Corner, by translation: CGPoint, minWidth: CGFloat) -> CGRect {
        let local = rotateVector(translation, degrees: -rotation)
        let p = corner.point(in: rect)
        let r = resized(rect, dragging: corner, to: CGPoint(x: p.x + local.x, y: p.y + local.y), minWidth: minWidth)
        guard rotation != 0 else { return r }
        // 回す前の枠では、反対側の角は同じ所にある。回す中心（枠の中心）が動いたぶんを戻す。
        let anchor = corner.opposite.point(in: rect)
        let before = rotate(anchor, around: CGPoint(x: rect.midX, y: rect.midY), degrees: rotation)
        let after = rotate(anchor, around: CGPoint(x: r.midX, y: r.midY), degrees: rotation)
        return r.offsetBy(dx: before.x - after.x, dy: before.y - after.y)
    }
}

// MARK: - 切り抜き

/// 切り抜く範囲（0〜1 の割合）。四隅・四辺のつまみで自由な四角に変えられる（Dart の CropRect と同じ）。
struct CropRect: Equatable, Sendable {
    var left: Double
    var top: Double
    var right: Double
    var bottom: Double

    static let full = CropRect(left: 0, top: 0, right: 1, bottom: 1)
    /// 一番小さい辺（割合）。これより小さくはしない。
    static let minSide = 0.08

    init(left: Double, top: Double, right: Double, bottom: Double) {
        self.left = left
        self.top = top
        self.right = right
        self.bottom = bottom
    }

    init(_ rect: CGRect) {
        self.init(left: Double(rect.minX), top: Double(rect.minY), right: Double(rect.maxX), bottom: Double(rect.maxY))
    }

    var width: Double { right - left }
    var height: Double { bottom - top }
    var cgRect: CGRect { CGRect(x: left, y: top, width: width, height: height) }
    var isFull: Bool { abs(left) < 1e-6 && abs(top) < 1e-6 && abs(right - 1) < 1e-6 && abs(bottom - 1) < 1e-6 }

    /// つまみ handle で、辺を dx・dy（割合）だけ動かす。中をつかんだときは形を変えずに動かす。
    func dragged(_ handle: CropHandle, dx: Double, dy: Double) -> CropRect {
        var l = left, t = top, r = right, b = bottom
        if handle == .move {
            let mx = min(max(dx, -l), 1 - r)
            let my = min(max(dy, -t), 1 - b)
            return CropRect(left: l + mx, top: t + my, right: r + mx, bottom: b + my)
        }
        if handle.movesLeft { l = min(max(l + dx, 0), r - Self.minSide) }
        if handle.movesRight { r = min(max(r + dx, l + Self.minSide), 1) }
        if handle.movesTop { t = min(max(t + dy, 0), b - Self.minSide) }
        if handle.movesBottom { b = min(max(b + dy, t + Self.minSide), 1) }
        return CropRect(left: l, top: t, right: r, bottom: b)
    }

    /// 点（割合）に一番近いつまみ。角を先に、次に辺、どれでもなく中なら .move。外なら nil。
    /// tolerance は割合での「つかめる」幅（縦横で違ってよい）。
    func handle(at p: CGPoint, tolerance: CGSize) -> CropHandle? {
        let x = Double(p.x), y = Double(p.y)
        let tx = Double(tolerance.width), ty = Double(tolerance.height)
        let nearLeft = abs(x - left) <= tx, nearRight = abs(x - right) <= tx
        let nearTop = abs(y - top) <= ty, nearBottom = abs(y - bottom) <= ty
        let withinX = x >= left - tx && x <= right + tx
        let withinY = y >= top - ty && y <= bottom + ty
        guard withinX, withinY else { return nil }
        switch (nearLeft, nearRight, nearTop, nearBottom) {
        case (true, _, true, _): return .topLeft
        case (_, true, true, _): return .topRight
        case (true, _, _, true): return .bottomLeft
        case (_, true, _, true): return .bottomRight
        default: break
        }
        if nearLeft { return .left }
        if nearRight { return .right }
        if nearTop { return .top }
        if nearBottom { return .bottom }
        return cgRect.contains(p) ? .move : nil
    }
}

enum CropHandle: CaseIterable, Sendable {
    case move, topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    var movesLeft: Bool { self == .topLeft || self == .left || self == .bottomLeft }
    var movesRight: Bool { self == .topRight || self == .right || self == .bottomRight }
    var movesTop: Bool { self == .topLeft || self == .top || self == .topRight }
    var movesBottom: Bool { self == .bottomLeft || self == .bottom || self == .bottomRight }
}

/// 切り抜き・90度の回転の計算と、画素への焼き込み。
/// 「見えている向き」は、元の画像を時計回りに quarterTurns × 90度 回した向き。
enum ImageCropGeometry {
    /// 0〜3 に揃える。
    static func normalizedTurns(_ turns: Int) -> Int { ((turns % 4) + 4) % 4 }

    /// 回した後の大きさ（90度・270度なら縦横が入れ替わる）。
    static func rotatedSize(_ size: CGSize, quarterTurns: Int) -> CGSize {
        normalizedTurns(quarterTurns) % 2 == 0 ? size : CGSize(width: size.height, height: size.width)
    }

    /// 見えている向きでの範囲（割合）を、元の画像の範囲（割合）へ。
    static func sourceRect(fromDisplayed d: CropRect, quarterTurns: Int) -> CropRect {
        switch normalizedTurns(quarterTurns) {
        case 1:
            // 時計回り90度: 見え (x, y) = (1 - v, u)。元 u = y、v = 1 - x。
            return CropRect(left: d.top, top: 1 - d.right, right: d.bottom, bottom: 1 - d.left)
        case 2:
            return CropRect(left: 1 - d.right, top: 1 - d.bottom, right: 1 - d.left, bottom: 1 - d.top)
        case 3:
            // 時計回り270度: 見え (x, y) = (v, 1 - u)。元 u = 1 - y、v = x。
            return CropRect(left: 1 - d.bottom, top: d.left, right: 1 - d.top, bottom: d.right)
        default:
            return d
        }
    }

    /// 元の画像の範囲（割合）を、見えている向きでの範囲へ（sourceRect の逆）。
    static func displayedRect(fromSource s: CropRect, quarterTurns: Int) -> CropRect {
        switch normalizedTurns(quarterTurns) {
        case 1:
            return CropRect(left: 1 - s.bottom, top: s.left, right: 1 - s.top, bottom: s.right)
        case 2:
            return CropRect(left: 1 - s.right, top: 1 - s.bottom, right: 1 - s.left, bottom: 1 - s.top)
        case 3:
            return CropRect(left: s.top, top: 1 - s.right, right: s.bottom, bottom: 1 - s.left)
        default:
            return s
        }
    }

    /// 元の画像の範囲（割合）を、画素の枠へ（はみ出しは切り、1画素より小さくしない）。
    static func pixelRect(_ s: CropRect, imageWidth: Int, imageHeight: Int) -> CGRect {
        let w = Double(imageWidth), h = Double(imageHeight)
        let x0 = min(max((s.left * w).rounded(), 0), max(w - 1, 0))
        let y0 = min(max((s.top * h).rounded(), 0), max(h - 1, 0))
        let x1 = min(max((s.right * w).rounded(), x0 + 1), w)
        let y1 = min(max((s.bottom * h).rounded(), y0 + 1), h)
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    /// 切り抜いて、時計回りに quarterTurns × 90度 回した画像を作る（画素に焼き込む）。重いので裏で呼ぶ。
    static func render(_ image: CGImage, crop s: CropRect, quarterTurns: Int) -> CGImage? {
        let rect = pixelRect(s, imageWidth: image.width, imageHeight: image.height)
        let whole = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let croppedOrNil: CGImage? = rect == whole ? image : image.cropping(to: rect)
        guard let cropped = croppedOrNil else { return nil }
        let turns = normalizedTurns(quarterTurns)
        guard turns != 0 else { return cropped }
        let w = cropped.width, h = cropped.height
        let out = rotatedSize(CGSize(width: w, height: h), quarterTurns: turns)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: nil, width: Int(out.width), height: Int(out.height), bitsPerComponent: 8, bytesPerRow: 0,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else { return nil }
        context.interpolationQuality = .high
        // CGContext は y が上向き。見た目で時計回りに回すには、負の角度で回す。
        context.translateBy(x: out.width / 2, y: out.height / 2)
        context.rotate(by: -CGFloat(turns) * .pi / 2)
        context.draw(cropped, in: CGRect(x: -CGFloat(w) / 2, y: -CGFloat(h) / 2, width: CGFloat(w), height: CGFloat(h)))
        return context.makeImage()
    }

    /// ページに貼ってある画像を切り抜き・回したあとの ImageNote。
    /// 切り抜きは画素に焼き込む（新しい画像キー）。90度の回転は rotation に足す（今のアプリと同じく枠の中心で回す）。
    /// 枠は中心を保ち、切り抜いた割合だけ小さくする（画素1つあたりの大きさは変えない）。
    static func croppedNote(_ note: ImageNote, crop s: CropRect, addedQuarterTurns: Int, newKey: String) -> ImageNote {
        var result = note
        result.imageKey = newKey
        let w = note.rect.width * CGFloat(s.width)
        let h = note.rect.height * CGFloat(s.height)
        result.rect = CGRect(x: note.rect.midX - w / 2, y: note.rect.midY - h / 2, width: w, height: h)
        result.rotation = ImageGeometry.normalizedDegrees(note.rotation + Double(addedQuarterTurns) * 90)
        return result
    }

    /// rotation のうち 90度の倍数のぶん（切り抜きの画面を開くときの向き）。倍数でなければ 0。
    static func quarterTurns(of rotation: Double) -> Int {
        let r = ImageGeometry.normalizedDegrees(rotation)
        let turns = (r / 90).rounded()
        guard abs(r - turns * 90) < 0.01 else { return 0 }
        return normalizedTurns(Int(turns))
    }
}
