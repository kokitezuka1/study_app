import Foundation

/// ペンの設定を端末に保存する（Dart の PenStyleStore と同じ役目。保存先は UserDefaults）。
/// - ペンケース `notes.penCase.v1`: Dart の PenSlot と同じ形の JSON の並び。
///   前の形（`notes.pens.v1` の [{color, width}] の2本）があれば読み替える。
/// - 自分で作った色 `notes.penCustomColors.v1`、よく使う色・太さ `notes.penPresets.v1`、消しゴム `notes.eraser.v1`。
struct PenStore {
    static let penCaseKey = "notes.penCase.v1"
    static let legacyPensKey = "notes.pens.v1"
    static let customColorsKey = "notes.penCustomColors.v1"
    static let presetsKey = "notes.penPresets.v1"
    static let eraserKey = "notes.eraser.v1"

    /// ツールバーに並べられるペンの数。
    static let maxPens = 8

    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// 初めて使うときのペンケース（黒と青のペン、黄色の蛍光ペン）。
    static func defaultPens() -> [PenSettings] {
        [
            PenSettings(id: "pen", type: .pen, color: 0xFF00_0000, size: 3 * 500 / StudyPage.blankWidth),
            PenSettings(id: "pen-blue", type: .pen, color: 0xFF1E_63D6, size: 3 * 500 / StudyPage.blankWidth),
            PenSettings.defaults(.highlighter, id: "highlighter"),
        ]
    }

    // MARK: ペンケース

    func loadPens() -> [PenSettings] {
        let decoder = JSONDecoder()
        if let data = defaults.data(forKey: Self.penCaseKey),
           let saved = try? decoder.decode([LossyPen].self, from: data) {
            let pens = Array(saved.compactMap(\.pen).prefix(Self.maxPens))
            if !pens.isEmpty { return pens }
        }
        // 前の形（ペン1・ペン2の色と太さ）。蛍光ペンを足しておく。
        if let data = defaults.data(forKey: Self.legacyPensKey),
           let saved = try? decoder.decode([LegacyPen].self, from: data), !saved.isEmpty {
            var pens = saved.enumerated().map { index, pen in
                PenSettings(id: index == 0 ? "pen" : "pen-\(index + 1)", type: .pen, color: pen.color,
                            size: pen.width * 500 / StudyPage.blankWidth)
            }
            pens.append(PenSettings.defaults(.highlighter, id: "highlighter"))
            return pens
        }
        return Self.defaultPens()
    }

    func savePens(_ pens: [PenSettings]) {
        guard let data = try? JSONEncoder().encode(pens) else { return }
        defaults.set(data, forKey: Self.penCaseKey)
    }

    // MARK: 自分で作った色

    func loadCustomColors() -> [Int] {
        guard let saved = defaults.array(forKey: Self.customColorsKey) else { return [] }
        return Array(saved.compactMap { ($0 as? NSNumber)?.intValue }.suffix(PenPalette.maxCustomColors))
    }

    func saveCustomColors(_ colors: [Int]) {
        defaults.set(colors.map { NSNumber(value: $0) }, forKey: Self.customColorsKey)
    }

    // MARK: よく使う色・太さ

    func loadPresets() -> PenPresets {
        guard let data = defaults.data(forKey: Self.presetsKey),
              let saved = try? JSONDecoder().decode(PenPresets.self, from: data) else { return PenPresets() }
        return saved
    }

    func savePresets(_ presets: PenPresets) {
        guard let data = try? JSONEncoder().encode(presets) else { return }
        defaults.set(data, forKey: Self.presetsKey)
    }

    // MARK: 消しゴム

    func loadEraser() -> EraserSettings {
        guard let data = defaults.data(forKey: Self.eraserKey),
              let saved = try? JSONDecoder().decode(EraserSettings.self, from: data) else { return EraserSettings() }
        return saved
    }

    func saveEraser(_ eraser: EraserSettings) {
        guard let data = try? JSONEncoder().encode(eraser) else { return }
        defaults.set(data, forKey: Self.eraserKey)
    }

    // MARK: 読み方

    /// 読めない1本（消しゴム・投げ縄・レーザーなど、線を書かない道具）は飛ばす。
    private struct LossyPen: Decodable {
        var pen: PenSettings?

        private enum CodingKeys: String, CodingKey { case type }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let name = try? c.decodeIfPresent(String.self, forKey: .type)
            if name != nil, PenType.fromFlutterName(name) == nil {
                pen = nil
            } else {
                pen = try? PenSettings(from: decoder)
            }
        }
    }

    private struct LegacyPen: Decodable {
        var color: Int
        var width: Double
    }
}
