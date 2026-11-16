#if os(iOS)
import Flutter
#else
import FlutterMacOS
#endif
import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// PDFのページを、端末の描画(CoreGraphics)で画像にする(lib/data/import_service.dart から使う)。
///
/// Flutterのプラグインで1ページずつ描いてPNGにするより速い:
/// - 描画と画像化(ImageIO)をネイティブで行い、何ページかを同時に進める。
/// - 文字がにじまないようPNGにし、写真・スキャンで大きくなりすぎるページだけJPEGにする。
final class PdfPageRenderer {
  private let channel: FlutterMethodChannel
  private var documents: [String: Data] = [:]
  private let queue = DispatchQueue(label: "printnote.pdf", qos: .userInitiated, attributes: .concurrent)

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "study_app/pdf", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "open":
      guard let data = (args["bytes"] as? FlutterStandardTypedData)?.data,
        let provider = CGDataProvider(data: data as CFData),
        let doc = CGPDFDocument(provider)
      else {
        result(FlutterError(code: "invalid_pdf", message: "PDFを読めませんでした", details: nil))
        return
      }
      if doc.isEncrypted && !doc.unlockWithPassword("") {
        result(FlutterError(code: "locked_pdf", message: "鍵のかかったPDFは読めません", details: nil))
        return
      }
      let token = UUID().uuidString
      documents[token] = data
      result(["token": token, "pages": doc.numberOfPages])

    case "renderPage":
      guard let token = args["token"] as? String, let data = documents[token],
        let index = (args["index"] as? NSNumber)?.intValue
      else {
        result(FlutterError(code: "invalid_args", message: "ページの指定が正しくありません", details: nil))
        return
      }
      let longSide = (args["longSide"] as? NSNumber)?.doubleValue ?? 3600
      let minDpi = (args["minDpi"] as? NSNumber)?.doubleValue ?? 36
      let maxDpi = (args["maxDpi"] as? NSNumber)?.doubleValue ?? 400
      let pngLimit = (args["pngLimit"] as? NSNumber)?.intValue ?? 5 * 1024 * 1024
      queue.async {
        // ページごとに文書を開き直す(同じ文書を複数のスレッドで描かないため。解析は速い)。
        let encoded = Self.render(
          data: data, index: index, longSide: longSide, minDpi: minDpi, maxDpi: maxDpi,
          pngLimit: pngLimit)
        DispatchQueue.main.async {
          if let encoded {
            result(FlutterStandardTypedData(bytes: encoded))
          } else {
            result(FlutterError(code: "render_failed", message: "PDFのページを画像にできませんでした", details: nil))
          }
        }
      }

    case "info":
      // 目次づくり用: PDFの文字の層(ページごとの文字と大きい文字の行)としおり(アウトライン)。
      guard let data = (args["bytes"] as? FlutterStandardTypedData)?.data else {
        result(FlutterError(code: "invalid_args", message: "PDFを読めませんでした", details: nil))
        return
      }
      queue.async {
        let info = Self.info(data: data)
        DispatchQueue.main.async { result(info) }
      }

    case "close":
      if let token = args["token"] as? String { documents[token] = nil }
      result(nil)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  static func render(
    data: Data, index: Int, longSide: Double, minDpi: Double, maxDpi: Double, pngLimit: Int
  ) -> Data? {
    guard let provider = CGDataProvider(data: data as CFData),
      let doc = CGPDFDocument(provider)
    else { return nil }
    if doc.isEncrypted { _ = doc.unlockWithPassword("") }
    guard let page = doc.page(at: index + 1) else { return nil }
    let box = page.getBoxRect(.cropBox)
    let angle = ((Int(page.rotationAngle) % 360) + 360) % 360
    let turned = angle == 90 || angle == 270
    let points = turned ? CGSize(width: box.height, height: box.width) : box.size
    let longInches = max(points.width, points.height) / 72
    guard longInches > 0 else { return nil }
    let dpi = min(max(longSide / Double(longInches), minDpi), maxDpi)
    let scale = CGFloat(dpi / 72)
    let width = max(1, Int((points.width * scale).rounded()))
    let height = max(1, Int((points.height * scale).rounded()))

    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
      let ctx = CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    ctx.interpolationQuality = .high
    ctx.setShouldAntialias(true)
    ctx.scaleBy(x: scale, y: scale)
    // 回転を含めて、ページがちょうど収まるようにする(拡大はここではしない)。
    ctx.concatenate(
      page.getDrawingTransform(
        .cropBox, rect: CGRect(origin: .zero, size: points), rotate: 0,
        preserveAspectRatio: true))
    ctx.drawPDFPage(page)
    guard let image = ctx.makeImage() else { return nil }

    if let png = encode(image, type: UTType.png, quality: nil), png.count <= pngLimit {
      return png
    }
    return encode(image, type: UTType.jpeg, quality: 0.93)
  }

  /// PDFKit で、ページごとの文字・大きい文字の行・しおりを取り出す。
  /// 戻り値: { pages: [{ text, headings: [String] }], outline: [{ title, level, page }] }(page は0から)
  static func info(data: Data) -> [String: Any] {
    guard let doc = PDFDocument(data: data) else { return ["pages": [], "outline": []] }
    if doc.isLocked { _ = doc.unlock(withPassword: "") }
    var pages: [[String: Any]] = []
    for i in 0..<doc.pageCount {
      guard let page = doc.page(at: i) else {
        pages.append(["text": "", "headings": []])
        continue
      }
      pages.append([
        "text": page.string ?? "",
        "headings": largeLines(of: page),
      ])
    }
    var outline: [[String: Any]] = []
    if let root = doc.outlineRoot {
      collect(outline: root, level: 0, doc: doc, into: &outline)
    }
    return ["pages": pages, "outline": outline]
  }

  private static func collect(
    outline node: PDFOutline, level: Int, doc: PDFDocument, into out: inout [[String: Any]]
  ) {
    for i in 0..<node.numberOfChildren {
      guard let child = node.child(at: i) else { continue }
      if let title = child.label?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty,
        let page = child.destination?.page
      {
        let index = doc.index(for: page)
        if index != NSNotFound {
          out.append(["title": title, "level": level + 1, "page": index])
        }
      }
      collect(outline: child, level: level + 1, doc: doc, into: &out)
    }
  }

  /// ページの文字の層で、周りより大きい文字(中央値の1.4倍以上)だけでできた短い行。
  private static func largeLines(of page: PDFPage) -> [String] {
    guard let attributed = page.attributedString, attributed.length > 0 else { return [] }
    let whole = attributed.string as NSString
    var lines: [(text: String, size: CGFloat)] = []
    var location = 0
    while location < whole.length {
      let range = whole.lineRange(for: NSRange(location: location, length: 0))
      location = NSMaxRange(range)
      let text = whole.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
      if text.isEmpty { continue }
      var size: CGFloat = 0
      attributed.enumerateAttribute(.font, in: range) { value, _, _ in
        #if os(iOS)
        if let font = value as? UIFont { size = max(size, font.pointSize) }
        #else
        if let font = value as? NSFont { size = max(size, font.pointSize) }
        #endif
      }
      if size > 0 { lines.append((text, size)) }
    }
    guard lines.count >= 2 else { return [] }
    let sorted = lines.map { $0.size }.sorted()
    let median = sorted[sorted.count / 2]
    return lines.filter { $0.size >= median * 1.4 && $0.text.count >= 2 && $0.text.count <= 40 }
      .prefix(3).map { $0.text }
  }

  private static func encode(_ image: CGImage, type: UTType, quality: Double?) -> Data? {
    let out = NSMutableData()
    guard let dest = CGImageDestinationCreateWithData(out, type.identifier as CFString, 1, nil)
    else { return nil }
    var props: [CFString: Any] = [:]
    if let quality { props[kCGImageDestinationLossyCompressionQuality] = quality }
    CGImageDestinationAddImage(dest, image, props as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { return nil }
    return out as Data
  }
}
