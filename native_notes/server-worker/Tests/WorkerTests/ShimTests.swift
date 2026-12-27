import CoreShims
import Foundation
import XCTest
@testable import PrintNoteNotes

/// アプリの部品の代わりに書いたもの（ハッシュ・JSON の読み書き）が、本物と同じ答えを出すか。
final class ShimTests: XCTestCase {
    /// 正解は Python の hashlib で作った（長さ 0〜199 のハッシュを全部つないだもののハッシュ）。
    func testHashesMatchTheRealOnes() {
        func all(_ hash: (Data) -> [UInt8]) -> String {
            var joined = Data()
            for n in 0..<200 { joined.append(contentsOf: hash(Data((0..<n).map { UInt8(($0 * 7 + n) % 256) }))) }
            return hash(joined).map { String(format: "%02x", $0) }.joined()
        }
        XCTAssertEqual(all { Insecure.SHA1.hash(data: $0) }, "c2add6cb3908952ddaf192d7f14c30588649e3b5")
        XCTAssertEqual(all { SHA256.hash(data: $0) }, "8c7c9ff69da76fc28823a1cb97268672663e628e1ea955868b16db46bab0545d")
    }

    func testFastJSONReadsAndWritesLikeTheStandardOne() throws {
        var random = Seeded(s: 7)
        let words = ["", "光合成", "a\"b\\c/d", "改行\n\t\r", "絵文字👩‍👩‍👧🇯🇵", "\u{0001}\u{001F}\u{007F}", "が\u{3099}", "\u{2028}"]
        func make(_ depth: Int) -> JSONValue {
            switch Int.random(in: 0..<(depth > 4 ? 7 : 9), using: &random) {
            case 0: return .null
            case 1: return .bool(.random(using: &random))
            case 2: return .number(Double(Int64.random(in: -5_000_000_000_000...5_000_000_000_000, using: &random)))
            case 3: return .number((Double.random(in: -2000...2000, using: &random) * 100).rounded() / 100)
            case 4: return .number(Double.random(in: -1...1, using: &random) * pow(10, Double(Int.random(in: -30...30, using: &random))))
            case 5, 6: return .string(words.randomElement(using: &random)!)
            case 7: return .array((0..<Int.random(in: 0...6, using: &random)).map { _ in make(depth + 1) })
            default:
                var o: [String: JSONValue] = [:]
                for i in 0..<Int.random(in: 0...6, using: &random) { o[words.randomElement(using: &random)! + "\(i)"] = make(depth + 1) }
                return .object(o)
            }
        }
        let encoder = JSONEncoder(), pretty = JSONEncoder()
        pretty.outputFormatting = [.prettyPrinted]
        for _ in 0..<400 {
            let value = JSONValue.array([make(0), make(1), make(1)])
            for data in [try encoder.encode(value), try pretty.encode(value), FastJSON.encode(value)] {
                XCTAssertEqual(FastJSON.decode(data), try JSONDecoder().decode(JSONValue.self, from: data))
                XCTAssertEqual(FastJSON.decode(data), value)
            }
        }
        XCTAssertEqual(FastJSON.decode(Data(#"["\u3042\ud83d\ude00\/",1e3,-0,0.1]"#.utf8)),
                       .array([.string("あ😀/"), .number(1000), .number(-0.0), .number(0.1)]))
        for bad in ["", "{", "[1,]", "[1 2]", "{\"a\"}", "{\"a\":1,}", "01", "1.", "-", "nul", "\"a", "[1]x", "\"\\ud83d\"", "\"\\x\"", "1e999"] {
            XCTAssertNil(FastJSON.decode(Data(bad.utf8)), bad)
        }
        XCTAssertNil(FastJSON.decode(Data([0x22, 0xFF, 0x22])), "こわれた UTF-8")
    }
}
