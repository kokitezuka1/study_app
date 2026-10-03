// スキャンしたPDF(教材)を、MacのVisionで文字に起こす。
// 見開きのページは左右に分け、本に印刷されたページ番号も拾う。
// 出力: 1ページ(本のページ)ごとに1行のJSON {"pdf": PDFのページ番号, "side": "L"/"R"/"", "number": 印刷のページ番号 or null, "text": 本文}
//
// 使い方: pdf_ocr <PDF> <出力.jsonl> [開始ページ(1から)] [終了ページ]
import AppKit
import PDFKit
import Vision

let args = CommandLine.arguments
guard args.count >= 3, let doc = PDFDocument(url: URL(fileURLWithPath: args[1])) else {
  FileHandle.standardError.write("usage: pdf_ocr <pdf> <out.jsonl> [from] [to]\n".data(using: .utf8)!)
  exit(1)
}
let from = args.count > 3 ? max(1, Int(args[3]) ?? 1) : 1
let to = args.count > 4 ? min(doc.pageCount, Int(args[4]) ?? doc.pageCount) : doc.pageCount
FileManager.default.createFile(atPath: args[2], contents: nil)
let out = FileHandle(forWritingAtPath: args[2])!

func render(_ page: PDFPage, longSide: CGFloat) -> CGImage? {
  let box = page.bounds(for: .mediaBox)
  let scale = longSide / max(box.width, box.height)
  let size = NSSize(width: box.width * scale, height: box.height * scale)
  let image = page.thumbnail(of: size, for: .mediaBox)
  return image.cgImage(forProposedRect: nil, context: nil, hints: nil)
}

struct Piece { let text: String; let box: CGRect }

func recognize(_ image: CGImage) -> [Piece] {
  let request = VNRecognizeTextRequest()
  request.recognitionLevel = .accurate
  request.recognitionLanguages = ["ja-JP", "en-US"]
  request.usesLanguageCorrection = true
  try? VNImageRequestHandler(cgImage: image).perform([request])
  return (request.results ?? []).compactMap { obs in
    guard let top = obs.topCandidates(1).first else { return nil }
    return Piece(text: top.string, box: obs.boundingBox)
  }
}

/// 上から下へ、同じ高さのものは左から右へ並べて行にする。
func layout(_ pieces: [Piece]) -> String {
  let sorted = pieces.sorted { $0.box.midY > $1.box.midY }
  var rows: [[Piece]] = []
  for p in sorted {
    if var last = rows.last, let ref = last.first,
       abs(ref.box.midY - p.box.midY) < max(ref.box.height, p.box.height) * 0.6 {
      last.append(p)
      rows[rows.count - 1] = last
    } else {
      rows.append([p])
    }
  }
  return rows.map { $0.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " ") }
    .joined(separator: "\n")
}

/// 上下の端にある、数字だけの文字(印刷のページ番号)。
func pageNumber(_ pieces: [Piece]) -> Int? {
  let candidates = pieces.filter { ($0.box.midY < 0.07 || $0.box.midY > 0.93) }
    .compactMap { p -> Int? in
      let t = p.text.trimmingCharacters(in: .whitespaces)
      guard t.count <= 3, let n = Int(t), n > 0 else { return nil }
      return n
    }
  return candidates.first
}

for index in (from - 1)..<to {
  autoreleasepool {
    guard let page = doc.page(at: index), let image = render(page, longSide: 3200) else { return }
    let spread = image.width > Int(Double(image.height) * 1.15)
    var halves: [(String, CGImage)] = []
    if spread {
      let w = image.width / 2
      if let l = image.cropping(to: CGRect(x: 0, y: 0, width: w, height: image.height)),
         let r = image.cropping(to: CGRect(x: w, y: 0, width: image.width - w, height: image.height)) {
        halves = [("L", l), ("R", r)]
      }
    } else {
      halves = [("", image)]
    }
    for (side, half) in halves {
      let pieces = recognize(half)
      var row: [String: Any] = ["pdf": index + 1, "side": side, "text": layout(pieces)]
      row["number"] = pageNumber(pieces) ?? NSNull()
      let data = try! JSONSerialization.data(withJSONObject: row)
      out.write(data)
      out.write("\n".data(using: .utf8)!)
    }
    FileHandle.standardError.write("page \(index + 1)/\(to)\n".data(using: .utf8)!)
  }
}
out.closeFile()
