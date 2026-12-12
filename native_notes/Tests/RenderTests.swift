import XCTest
@testable import NativeNotes

/// 今のアプリで書いた線(インク・図形・マーカー)を、同じ形で描く準備ができるか。
final class RenderTests: XCTestCase {
  private let inkJSON: JSONValue = .object([
    "sen": .double(0.6), "gain": .double(1.2), "shp": .double(0.3), "op": .double(0.8), "sp": .double(1.5),
  ])

  func testInkStyleFromJSON() throws {
    let style = try XCTUnwrap(InkStrokeStyle(json: inkJSON))
    XCTAssertEqual(style.sensitivity, 0.6)
    XCTAssertEqual(style.pressureGain, 1.2)
    XCTAssertEqual(style.sharpness, 0.3)
    XCTAssertEqual(style.opacity, 0.8)
    XCTAssertEqual(style.spacing, 1.5)
    XCTAssertEqual(style.pattern, .solid)
    XCTAssertNil(InkStrokeStyle(json: nil))
    // 書き戻すと Dart と同じキー(solid のときは pat なし)。
    guard case .object(let o) = style.json else { return XCTFail() }
    XCTAssertEqual(Set(o.keys), ["sen", "gain", "shp", "op", "sp"])
  }

  func testInkStrokeIsFilledOutline() {
    let points = (0..<20).map { CGPoint(x: Double($0) * 10, y: 100 + sin(Double($0) / 3) * 20) }
    let s = Stroke(color: 0xFF00_0000, width: 6, points: points,
                   pressures: Array(repeating: 0.5, count: points.count), ink: inkJSON)
    XCTAssertTrue(s.usesInkOutline)
    let r = StrokeRenderer.render(s, pageWidth: 1600)
    XCTAssertTrue(r.isFill)
    for p in points { XCTAssertTrue(r.bounds.contains(p)) }
  }

  func testInkNeedsPressureForEveryPoint() {
    let s = Stroke(color: 0, width: 6, points: [.zero, CGPoint(x: 10, y: 0)], pressures: [0.5], ink: inkJSON)
    XCTAssertFalse(s.usesInkOutline)
    XCTAssertFalse(StrokeRenderer.render(s, pageWidth: 1600).isFill)
  }

  func testMarkerAndPencilColors() {
    let marker = Stroke(color: 0xFFFF_EB3B, width: 20, isMarker: true, points: [.zero, CGPoint(x: 5, y: 5)])
    XCTAssertEqual(StrokeRenderer.displayColor(for: marker).alpha, 0.40, accuracy: 0.001)
    let pencil = Stroke(color: 0xFF00_0000, width: 4, points: [.zero, CGPoint(x: 5, y: 5)], kind: "pencil")
    XCTAssertEqual(StrokeRenderer.displayColor(for: pencil).alpha, 0.72, accuracy: 0.001)
    XCTAssertEqual(StrokeRenderer.render(marker, pageWidth: 1600).lineCap, .square)
  }

  func testShapesHitOnTheirEdges() {
    let rect = Stroke(color: 0, width: 2, points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 100)], shape: "rectangle")
    XCTAssertTrue(StrokeGeometry.hit(rect, point: CGPoint(x: 50, y: 1), radius: 2))
    // 四角の真ん中は辺から遠いので当たらない(ふつうの線なら対角線で当たる)。
    XCTAssertFalse(StrokeGeometry.hit(rect, point: CGPoint(x: 50, y: 50), radius: 2))

    let ellipse = Stroke(color: 0, width: 2, points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 50)], shape: "ellipse")
    XCTAssertTrue(StrokeGeometry.hit(ellipse, point: CGPoint(x: 100, y: 25), radius: 2))
    XCTAssertFalse(StrokeGeometry.hit(ellipse, point: CGPoint(x: 50, y: 25), radius: 2))
  }

  func testShapePathsExist() {
    for shape in ["line", "rectangle", "ellipse", "arrow", "triangle", "axes", "polygon", "curve"] {
      let s = Stroke(color: 0, width: 3,
                     points: [CGPoint(x: 10, y: 10), CGPoint(x: 80, y: 30), CGPoint(x: 120, y: 90)],
                     shape: shape)
      let r = StrokeRenderer.render(s, pageWidth: 1600)
      XCTAssertFalse(r.isFill, shape)
      XCTAssertFalse(r.path.isEmpty, shape)
      XCTAssertTrue(StrokeGeometry.drawBounds(of: s).contains(r.bounds.insetBy(dx: 2, dy: 2)), shape)
    }
  }

  func testSmoothPathEndsAtLastPoint() {
    let pts = [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 10), CGPoint(x: 20, y: 0)]
    XCTAssertEqual(StrokeRenderer.smoothPath(pts).currentPoint, CGPoint(x: 20, y: 0))
  }
}
