import Foundation

// 今のアプリ(study_app/lib/models/models.dart)と同じ形のデータ。
// キー名は Dart の toJson / fromJson と合わせる。段1で使わない項目は `extra` にそのまま持つ。
// 座標・太さはすべて「ページ座標」(ページの左上が原点、単位は元画像のピクセル)。

/// 手書きの線。Dart の `Stroke`。
struct Stroke: Equatable, Sendable, Identifiable {
  var id: String
  /// ARGB の整数(Dart の Color.value と同じ)。
  var color: Int
  var width: Double
  var isMarker: Bool
  var points: [CGPoint]
  /// 各点の筆圧(0...1)。`ink` が無い線では表示に使わない(Dart と同じ)。
  var pressures: [Double]?
  /// 図形の種類(line, rectangle …)。段1では作らないが、読んだ値は残す。
  var shape: String?
  /// ペンの種類(nil=ふつう、"pencil"、"fountain")。
  var kind: String?
  /// 筆圧で太さが変わるインクの設定。段1では作らないが、読んだ値は残す。
  var ink: JSONValue?
  var extra: [String: JSONValue] = [:]

  init(
    id: String = newId(),
    color: Int,
    width: Double,
    isMarker: Bool = false,
    points: [CGPoint],
    pressures: [Double]? = nil,
    shape: String? = nil,
    kind: String? = nil,
    ink: JSONValue? = nil
  ) {
    self.id = id
    self.color = color
    self.width = width
    self.isMarker = isMarker
    self.points = points
    self.pressures = pressures
    self.shape = shape
    self.kind = kind
    self.ink = ink
  }

  var isPencil: Bool { kind == "pencil" }
}

extension Stroke: Codable {
  private static let known: Set<String> = ["id", "color", "width", "marker", "pts", "prs", "shape", "k", "ink"]

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: AnyKey.self)
    id = try c.decode(String.self, forKey: AnyKey("id"))
    if let i = try? c.decode(Int.self, forKey: AnyKey("color")) {
      color = i
    } else {
      color = Int(try c.decode(Double.self, forKey: AnyKey("color")))
    }
    width = try c.decode(Double.self, forKey: AnyKey("width"))
    isMarker = try c.decodeIfPresent(Bool.self, forKey: AnyKey("marker")) ?? false
    let raw = try c.decode([Double].self, forKey: AnyKey("pts"))
    var pts: [CGPoint] = []
    pts.reserveCapacity(raw.count / 2)
    var i = 0
    while i + 1 < raw.count {
      pts.append(CGPoint(x: raw[i], y: raw[i + 1]))
      i += 2
    }
    points = pts
    pressures = try c.decodeIfPresent([Double].self, forKey: AnyKey("prs"))
    shape = try c.decodeIfPresent(String.self, forKey: AnyKey("shape"))
    kind = try c.decodeIfPresent(String.self, forKey: AnyKey("k"))
    ink = try c.decodeIfPresent(JSONValue.self, forKey: AnyKey("ink"))
    extra = try c.extras(excluding: Self.known)
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: AnyKey.self)
    try c.encode(id, forKey: AnyKey("id"))
    try c.encode(color, forKey: AnyKey("color"))
    try c.encode(r2(width), forKey: AnyKey("width"))
    try c.encode(isMarker, forKey: AnyKey("marker"))
    var flat: [Double] = []
    flat.reserveCapacity(points.count * 2)
    for p in points {
      flat.append(r2(Double(p.x)))
      flat.append(r2(Double(p.y)))
    }
    try c.encode(flat, forKey: AnyKey("pts"))
    if let pressures { try c.encode(pressures.map(r2), forKey: AnyKey("prs")) }
    if let shape { try c.encode(shape, forKey: AnyKey("shape")) }
    if let kind { try c.encode(kind, forKey: AnyKey("k")) }
    if let ink { try c.encode(ink, forKey: AnyKey("ink")) }
    try c.encodeExtras(extra, excluding: Self.known)
  }
}

/// 1ページ。Dart の `StudyPage`。段1で使うのは大きさと線だけ。
struct StudyPage: Equatable, Sendable, Identifiable {
  var id: String
  /// 背景画像のキー(Dart の `img`)。段1の白紙ページには画像が無いので空文字。
  var imageKey: String
  var width: Double
  var height: Double
  var strokes: [Stroke]
  var extra: [String: JSONValue] = [:]

  init(id: String = newId(), imageKey: String = "", width: Double, height: Double,
       strokes: [Stroke] = [], extra: [String: JSONValue] = [:]) {
    self.id = id
    self.imageKey = imageKey
    self.width = width
    self.height = height
    self.strokes = strokes
    self.extra = extra
  }

  /// 白紙の A4 縦。幅は今のアプリのノートページ(1600px)に合わせ、高さを A4 の比にする。
  static let a4Width: Double = 1600
  static let a4Height: Double = (1600.0 * 297.0 / 210.0).rounded()

  /// 新しい白紙ページ。Dart の toJson が出す項目を初めから入れておく
  /// (Dart は `boardExpansion` が無いと古いデータとみなして 0.18 にするため)。
  static func blankA4() -> StudyPage {
    StudyPage(width: a4Width, height: a4Height, extra: dartPageDefaults())
  }

  static func dartPageDefaults() -> [String: JSONValue] {
    let layers = ["background", "handwriting", "images", "text", "studyMarks"]
    var visible: [String: JSONValue] = [:]
    var locked: [String: JSONValue] = [:]
    for l in layers {
      visible[l] = .bool(true)
      locked[l] = .bool(l == "background")
    }
    return [
      "boardExpansion": .int(0),
      "layers": .object(["visible": .object(visible), "locked": .object(locked)]),
      "backgroundSpacingMm": .int(8),
      "stickers": .array([]),
      "textNotes": .array([]),
      "imageNotes": .array([]),
      "questions": .array([]),
    ]
  }
}

extension StudyPage: Codable {
  private static let known: Set<String> = ["id", "img", "w", "h", "strokes"]

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: AnyKey.self)
    id = try c.decode(String.self, forKey: AnyKey("id"))
    imageKey = try c.decode(String.self, forKey: AnyKey("img"))
    width = try c.decode(Double.self, forKey: AnyKey("w"))
    height = try c.decode(Double.self, forKey: AnyKey("h"))
    strokes = try c.decodeIfPresent([Stroke].self, forKey: AnyKey("strokes")) ?? []
    extra = try c.extras(excluding: Self.known)
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: AnyKey.self)
    try c.encode(id, forKey: AnyKey("id"))
    try c.encode(imageKey, forKey: AnyKey("img"))
    try c.encode(width, forKey: AnyKey("w"))
    try c.encode(height, forKey: AnyKey("h"))
    try c.encode(strokes, forKey: AnyKey("strokes"))
    try c.encodeExtras(extra, excluding: Self.known)
  }
}

/// 1冊のノート。Dart の `StudyDocument`。
struct StudyDocument: Equatable, Sendable, Identifiable {
  var id: String
  var title: String
  /// ISO 8601 の文字列(Dart の toIso8601String / DateTime.parse と行き来できる形)。
  var created: String
  var updated: String
  var pages: [StudyPage]
  var extra: [String: JSONValue] = [:]

  init(id: String = newId(), title: String, created: String, updated: String,
       pages: [StudyPage], extra: [String: JSONValue] = [:]) {
    self.id = id
    self.title = title
    self.created = created
    self.updated = updated
    self.pages = pages
    self.extra = extra
  }

  /// 白紙1ページの新しいノート。
  static func new(title: String, now: Date = Date()) -> StudyDocument {
    let stamp = isoString(now)
    return StudyDocument(
      title: title, created: stamp, updated: stamp,
      pages: [.blankA4()], extra: dartDocumentDefaults())
  }

  static func dartDocumentDefaults() -> [String: JSONValue] {
    [
      "subject": .string(""),
      "group": .string(""),
      "sync": .bool(true),
      "reviews": .array([]),
      "aiQuizzes": .array([]),
      "aiWritten": .array([]),
      "studyGuides": .array([]),
      "chat": .array([]),
      "vocabulary": .array([]),
    ]
  }

  mutating func touch(_ now: Date = Date()) { updated = Self.isoString(now) }

  static func isoString(_ date: Date) -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.string(from: date)
  }

  static func parseDate(_ s: String) -> Date? {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let d = f.date(from: s) { return d }
    f.formatOptions = [.withInternetDateTime]
    if let d = f.date(from: s) { return d }
    // Dart はタイムゾーン無しの "2026-12-12T15:10:31.123456" を書くことがある(端末の時刻として読む)。
    let local = DateFormatter()
    local.locale = Locale(identifier: "en_US_POSIX")
    for fmt in ["yyyy-MM-dd'T'HH:mm:ss.SSSSSS", "yyyy-MM-dd'T'HH:mm:ss.SSS", "yyyy-MM-dd'T'HH:mm:ss"] {
      local.dateFormat = fmt
      if let d = local.date(from: s) { return d }
    }
    return nil
  }
}

extension StudyDocument: Codable {
  private static let known: Set<String> = ["id", "title", "created", "updated", "pages"]

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: AnyKey.self)
    id = try c.decode(String.self, forKey: AnyKey("id"))
    title = try c.decode(String.self, forKey: AnyKey("title"))
    created = try c.decode(String.self, forKey: AnyKey("created"))
    updated = try c.decode(String.self, forKey: AnyKey("updated"))
    pages = try c.decodeIfPresent([StudyPage].self, forKey: AnyKey("pages")) ?? []
    extra = try c.extras(excluding: Self.known)
  }

  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: AnyKey.self)
    try c.encode(id, forKey: AnyKey("id"))
    try c.encode(title, forKey: AnyKey("title"))
    try c.encode(created, forKey: AnyKey("created"))
    try c.encode(updated, forKey: AnyKey("updated"))
    try c.encode(pages, forKey: AnyKey("pages"))
    try c.encodeExtras(extra, excluding: Self.known)
  }
}

/// 一覧に出すための、ノートの名前と更新時刻だけ。
struct NoteSummary: Decodable, Equatable, Sendable, Identifiable {
  var id: String
  var title: String
  var updated: String
}
