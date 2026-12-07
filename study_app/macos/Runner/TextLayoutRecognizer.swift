#if os(iOS)
import Flutter
import UIKit
#else
import FlutterMacOS
import AppKit
#endif
import Vision

/// ページ画像(プリント+手書き)の文字を、行ごとの文字列と1文字ごとの位置として
/// 読み取る。ページ上での文字選択と、AIの暗記箇所の位置合わせに使う。
///
/// 戻り値: [{ "text": String, "box": [l, t, w, h], "chars": [l, t, w, h, ...] }]
/// 座標は画像左上を原点とする0〜1の正規化値。chars は Character ごとに4つずつ。
/// `lite: true` を渡すと chars を省く(目次づくりで、行の文字と大きさだけ欲しいとき)。
/// iOS と macOS で同じファイルを使う(macos/Runner にも同じ内容を置く)。
enum TextLayoutRecognizer {
  static func recognize(call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard
      let arguments = call.arguments as? [String: Any],
      let typedData = arguments["image"] as? FlutterStandardTypedData
    else {
      result(FlutterError(
        code: "invalid_image",
        message: "ページ画像を読み込めませんでした。",
        details: nil
      ))
      return
    }

    // 画像のデコードは大きなページでは重いので、メインスレッド(画面)ではなく裏で行う。
    DispatchQueue.global(qos: .userInitiated).async {
      guard let cgImage = Self.decodeImage(from: typedData.data) else {
        DispatchQueue.main.async {
          result(FlutterError(
            code: "invalid_image",
            message: "ページ画像を読み込めませんでした。",
            details: nil
          ))
        }
        return
      }
      let request = VNRecognizeTextRequest()
      request.recognitionLevel = .accurate
      request.usesLanguageCorrection = true
      let preferred = (arguments["languages"] as? [String]).flatMap {
        $0.isEmpty ? nil : $0
      } ?? ["ja-JP", "en-US"]
      if let supported = try? VNRecognizeTextRequest
        .supportedRecognitionLanguages(for: .accurate, revision: request.revision)
      {
        let available = preferred.filter(supported.contains)
        request.recognitionLanguages = available.isEmpty ? preferred : available
      } else {
        request.recognitionLanguages = preferred
      }
      do {
        try VNImageRequestHandler(cgImage: cgImage, options: [:]).perform([request])
        let lite = (arguments["lite"] as? Bool) ?? false
        let lines = (request.results ?? []).compactMap { Self.line(from: $0, lite: lite) }
        DispatchQueue.main.async { result(lines) }
      } catch {
        DispatchQueue.main.async {
          result(FlutterError(
            code: "recognition_failed",
            message: "文字を認識できませんでした。",
            details: error.localizedDescription
          ))
        }
      }
    }
  }

  private static func decodeImage(from data: Data) -> CGImage? {
    #if os(iOS)
    return UIImage(data: data)?.cgImage
    #else
    guard let image = NSImage(data: data) else { return nil }
    var rect = CGRect(origin: .zero, size: image.size)
    return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    #endif
  }

  private static func line(
    from observation: VNRecognizedTextObservation, lite: Bool = false
  ) -> [String: Any]? {
    guard let candidate = observation.topCandidates(1).first else { return nil }
    let text = candidate.string
    guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return nil
    }
    let lineBox = observation.boundingBox
    if lite {
      return [
        "text": text,
        "box": topLeftOrigin(lineBox),
        "confidence": Double(candidate.confidence),
      ]
    }
    var boxes: [CGRect] = []
    var degenerate = 0
    var index = text.startIndex
    while index < text.endIndex {
      let next = text.index(after: index)
      let box = (try? candidate.boundingBox(for: index..<next))?.boundingBox
      if let box, box.width > 0, box.height > 0 {
        boxes.append(box)
        // 1文字の範囲を聞いても行全体の矩形が返る言語がある。
        if text.count > 2 && box.width > lineBox.width * 0.8 { degenerate += 1 }
      } else {
        boxes.append(.null)
        degenerate += 1
      }
      index = next
    }
    if degenerate * 2 > boxes.count {
      boxes = proportionalBoxes(text: text, in: lineBox)
    } else {
      fillMissing(&boxes, text: text, in: lineBox)
    }

    var chars: [Double] = []
    chars.reserveCapacity(boxes.count * 4)
    for box in boxes {
      chars.append(contentsOf: topLeftOrigin(box))
    }
    return [
      "text": text,
      "box": topLeftOrigin(lineBox),
      "chars": chars,
      "confidence": Double(candidate.confidence),
    ]
  }

  /// Vision の左下原点の矩形を、左上原点の [l, t, w, h] にする。
  private static func topLeftOrigin(_ box: CGRect) -> [Double] {
    [Double(box.minX), Double(1 - box.maxY), Double(box.width), Double(box.height)]
  }

  /// 全角を1、半角を約0.55として、行の幅を文字に割り振る。
  private static func proportionalBoxes(text: String, in line: CGRect) -> [CGRect] {
    let weights = text.map(weight(of:))
    let total = max(weights.reduce(0, +), 0.0001)
    var x = line.minX
    return weights.map { w in
      let width = line.width * w / total
      defer { x += width }
      return CGRect(x: x, y: line.minY, width: width, height: line.height)
    }
  }

  private static func fillMissing(_ boxes: inout [CGRect], text: String, in line: CGRect) {
    guard boxes.contains(where: { $0.isNull }) else { return }
    let fallback = proportionalBoxes(text: text, in: line)
    for i in boxes.indices where boxes[i].isNull {
      boxes[i] = fallback[i]
    }
  }

  private static func weight(of character: Character) -> Double {
    if character.isWhitespace { return 0.35 }
    guard let scalar = character.unicodeScalars.first else { return 1 }
    return scalar.value < 0x2000 ? 0.55 : 1
  }
}
