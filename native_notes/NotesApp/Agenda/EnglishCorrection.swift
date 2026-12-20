import UIKit

// 英語の採点を「元の文を直す」形で見せる（12/20 の頼み）。
// サーバーの採点（grade_job.py）は ○× とひとことだけなので、英語の問題は、採点が終わった後にアプリから AI に
// 「生徒の文をそのまま直した文と、直した理由」を頼み、消す語に線・足す語に色を付けて見せる。
// 結果はこの端末に覚える（同じ答えでは頼み直さない）。サーバーの行は書き換えない。

struct EnglishCorrectionItem: Codable, Equatable, Sendable {
    var no: String
    var original: String
    var corrected: String
    var reason: String
}

enum EnglishCorrection {
    /// 英語の問題か（教科の名前で決める）。
    nonisolated static func applies(subject: String) -> Bool {
        let s = subject.lowercased()
        return s.contains("英") || s.contains("english") || s.contains("vintage") || s.contains("英作")
    }

    // MARK: 覚える

    nonisolated static func cacheKey(recordId: String, edited: Double) -> String {
        "problemBox.englishCorrection.\(recordId).\(Int(edited))"
    }

    static func cached(recordId: String, edited: Double, defaults: UserDefaults = .standard) -> [EnglishCorrectionItem]? {
        guard let data = defaults.data(forKey: cacheKey(recordId: recordId, edited: edited)) else { return nil }
        return try? JSONDecoder().decode([EnglishCorrectionItem].self, from: data)
    }

    static func store(_ items: [EnglishCorrectionItem], recordId: String, edited: Double, defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(items) else { return }
        defaults.set(data, forKey: cacheKey(recordId: recordId, edited: edited))
    }

    // MARK: 頼む

    nonisolated static let schema = """
    {"type":"object","properties":{"items":{"type":"array","items":{"type":"object","properties":{\
    "no":{"type":"string"},"original":{"type":"string"},"corrected":{"type":"string"},"reason":{"type":"string"}},\
    "required":["no","original","corrected","reason"]}}},"required":["items"]}
    """

    nonisolated static func prompt(problems: String, answer: String, modelAnswer: String, grading: String) -> String {
        """
        高校生の英語の答案を添削してください。採点ではなく「本人の書いた英文を、意味をなるべく変えずに正しく直す」添削です。
        ・問題ごとに、本人の英文（original）をそのまま写し、最小限の直しをした英文（corrected）を書く
        ・直す所が無ければ corrected は original と同じにし、reason は「このままで正しい」
        ・reason は日本語で短く（何をなぜ直したか。例: 三単現の s が抜けている）
        ・英文で答える問題でない（記号・語句を選ぶなど）ものは入れない
        ・答案が画像の時は、画像の英文を読み取って original にする
        JSON で {"items":[{"no":"1","original":"...","corrected":"...","reason":"..."}]} の形だけを返す。

        【問題】
        \(String(problems.prefix(4000)))

        【本人の答え】
        \(answer.isEmpty ? "（画像を見てください）" : String(answer.prefix(3000)))

        【模範解答】
        \(modelAnswer.isEmpty ? "（なし）" : String(modelAnswer.prefix(3000)))

        【採点の結果】
        \(grading.isEmpty ? "（なし）" : String(grading.prefix(1500)))
        """
    }

    nonisolated static func parse(_ raw: String) -> [EnglishCorrectionItem] {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}") {
            text = String(text[start...end])
        }
        struct Wrapper: Decodable { var items: [EnglishCorrectionItem] }
        guard let data = text.data(using: .utf8), let wrapper = try? JSONDecoder().decode(Wrapper.self, from: data) else { return [] }
        return wrapper.items.filter { !$0.original.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    static func request(item: ProblemBoxItem, answerImage: Data?) async throws -> [EnglishCorrectionItem] {
        let grading = item.resultItems.map { r -> String in
            let no = r["no"].map { $0 == .null ? "" : $0.plainText } ?? ""
            let ok = r["correct"]?.boolValue == true ? "○" : "×"
            return "問\(no) \(ok) \(r["comment"]?.stringValue ?? "")"
        }.joined(separator: "\n")
        var request = AIGenerateRequest(prompt: prompt(problems: item.problemsMd, answer: item.answerText,
                                                       modelAnswer: item.answersMd, grading: grading))
        request.json = true
        request.schema = schema
        request.model = .sonnet
        request.timeout = 120
        request.lean = true
        if let answerImage, let jpeg = UIImage(data: answerImage)?.jpegData(compressionQuality: 0.8) {
            request.images = [jpeg]
        }
        let raw = try await AIClient().generate(request)
        return parse(raw)
    }

    // MARK: 見せる

    /// 元の文と直した文を、語ごとに比べた1つの文にする: 消した語は赤の取り消し線、足した語は緑の太字。
    nonisolated static func diffText(original: String, corrected: String, font: UIFont) -> NSAttributedString {
        let a = tokens(original)
        let b = tokens(corrected)
        // 語の並びの一番長い共通部分（LCS）で、そろっている語・消した語・足した語に分ける。
        var table = Array(repeating: Array(repeating: 0, count: b.count + 1), count: a.count + 1)
        if !a.isEmpty, !b.isEmpty {
            for i in stride(from: a.count - 1, through: 0, by: -1) {
                for j in stride(from: b.count - 1, through: 0, by: -1) {
                    table[i][j] = norm(a[i]) == norm(b[j]) ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
                }
            }
        }
        let result = NSMutableAttributedString()
        let plain: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.label]
        let removed: [NSAttributedString.Key: Any] = [
            .font: font, .foregroundColor: UIColor.systemRed,
            .strikethroughStyle: NSUnderlineStyle.single.rawValue, .strikethroughColor: UIColor.systemRed,
        ]
        let bold = UIFont.systemFont(ofSize: font.pointSize, weight: .bold)
        let added: [NSAttributedString.Key: Any] = [.font: bold, .foregroundColor: UIColor.systemGreen]
        func append(_ word: String, _ attributes: [NSAttributedString.Key: Any]) {
            if result.length > 0 { result.append(NSAttributedString(string: " ", attributes: plain)) }
            result.append(NSAttributedString(string: word, attributes: attributes))
        }
        var i = 0, j = 0
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, norm(a[i]) == norm(b[j]) {
                append(b[j], plain); i += 1; j += 1
            } else if j < b.count, i == a.count || table[i][j + 1] >= table[i + 1][j] {
                append(b[j], added); j += 1
            } else {
                append(a[i], removed); i += 1
            }
        }
        return result
    }

    nonisolated private static func tokens(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    nonisolated private static func norm(_ word: String) -> String { word }
}
