import Foundation

// 調べた英単語を、単語帳の束「調べた英単語のカード」に足す（12/20「調べた英単語はカードに追加する」）。
// 表は英単語、裏は家のサーバーの AI に聞いた短い意味（つながらない時は、調べた文）。
// 同じ語のカードは足さない（AICardDeck.add が同じ表を飛ばす。家のサーバーが作る束 `lookup` に同じ語があっても足さない）。
// その場でカードにするので、この2か所（読み取りの「調べる」と「訳す」）からは家のサーバーへの lookupWord は送らない
// （送ると次の日に束 `lookup` にも同じ語ができて2枚になる）。単語帳の検索からの記録は今まで通り送る。

@MainActor
enum LookupWordCards {
    static let noteID = "lookup-words"
    static let noteTitle = "調べた英単語"

    /// 英単語（1〜6語）なら、意味を聞いてカードにする。足したら true を completion に返す。
    static func add(_ text: String, context: String, completion: (@MainActor (Bool) -> Void)? = nil) {
        guard let word = StudyLookupWord.word(of: text), let store = AppServices.shared?.cards.store else {
            completion?(false)
            return
        }
        if store.cardsOf("lookup").contains(where: { $0.front.lowercased() == word }) {
            completion?(false)
            return
        }
        let sentence = StudyLookupWord.context(context)
        Task { @MainActor in
            let meaning = await Self.meaning(of: word, context: sentence)
            var back = meaning ?? ""
            if !sentence.isEmpty, sentence.lowercased() != word {
                back += back.isEmpty ? sentence : "\n例: \(sentence)"
            }
            if back.isEmpty { back = "（意味はあとで調べる）" }
            var draft = AICardDraft(front: word, back: back)
            draft.kind = "word"
            let result = AICardDeck.add([draft], noteID: noteID, noteTitle: noteTitle, subject: "英語", to: store)
            completion?(!result.ids.isEmpty)
        }
    }

    /// AI に短い意味を聞く（失敗したら nil）。
    nonisolated static func meaning(of word: String, context: String) async -> String? {
        var request = AIGenerateRequest(prompt: """
        英単語「\(word)」の意味を、高校生向けに日本語で短く答えてください（品詞と意味だけ。20文字くらいまで。説明や記号は付けない）。
        \(context.isEmpty ? "" : "使われていた文: \(context)")
        """)
        request.model = .haiku
        request.lean = true
        request.timeout = 30
        guard let raw = try? await AIClient().generate(request) else { return nil }
        let line = raw.split(whereSeparator: \.isNewline).first.map(String.init)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return line.isEmpty ? nil : String(line.prefix(60))
    }
}
