import Foundation

/// AI の返事の文から、決まった形の JSON（`{"say":…, "actions":[…], "done":…}`）を取り出す。
/// コードブロック（```json … ```）の中でも、前後に文があっても、末尾のカンマが残っていても読む。
/// どうしても読めなければ、文をそのまま say にして「終わり」とする（何も実行しない）。
enum AgentReplyParser {
    nonisolated static func parse(_ text: String) -> AgentReply {
        for candidate in candidates(in: text) {
            if let parsed = reply(from: candidate) { return parsed }
        }
        let plain = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return AgentReply(say: plain, actions: [], done: true, structured: false)
    }

    // MARK: 候補を探す

    /// JSON のオブジェクトらしい部分を、見込みの高い順に返す（コードブロックの中 → 文の中の {…}）。
    nonisolated static func candidates(in text: String) -> [String] {
        var result: [String] = []
        for block in fencedBlocks(in: text) {
            result += balancedObjects(in: block)
        }
        result += balancedObjects(in: text)
        // 同じものを2回試さない。
        var seen = Set<String>()
        return result.filter { seen.insert($0).inserted }
    }

    /// ``` で囲まれた部分（言語名の行は飛ばす）。
    nonisolated static func fencedBlocks(in text: String) -> [String] {
        var blocks: [String] = []
        var rest = Substring(text)
        while let open = rest.range(of: "```") {
            let afterOpen = rest[open.upperBound...]
            guard let close = afterOpen.range(of: "```") else { break }
            var body = afterOpen[..<close.lowerBound]
            // 1行目が言語名（json など）なら外す。
            if let newline = body.firstIndex(of: "\n") {
                let first = body[..<newline].trimmingCharacters(in: .whitespaces)
                if !first.isEmpty && !first.contains("{") { body = body[body.index(after: newline)...] }
            }
            blocks.append(String(body))
            rest = afterOpen[close.upperBound...]
        }
        return blocks
    }

    /// 文の中の、括弧の対応がとれた一番外側の {…}（文字列の中の括弧は数えない）。
    nonisolated static func balancedObjects(in text: String) -> [String] {
        var objects: [String] = []
        var depth = 0
        var inString = false
        var escaped = false
        var start: String.Index?
        var i = text.startIndex
        while i < text.endIndex {
            let c = text[i]
            if inString {
                if escaped {
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == "\"" {
                    inString = false
                }
            } else {
                switch c {
                case "\"":
                    if depth > 0 { inString = true }
                case "{":
                    if depth == 0 { start = i }
                    depth += 1
                case "}":
                    if depth > 0 {
                        depth -= 1
                        if depth == 0, let s = start {
                            objects.append(String(text[s...i]))
                            start = nil
                        }
                    }
                default:
                    break
                }
            }
            i = text.index(after: i)
        }
        return objects
    }

    /// 文字列の外にある「, }」「, ]」のカンマを外す。
    nonisolated static func removingTrailingCommas(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        var inString = false
        var escaped = false
        var pendingComma = false
        var pendingSpace = ""
        for c in text {
            if inString {
                out.append(c)
                if escaped {
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == "\"" {
                    inString = false
                }
                continue
            }
            if pendingComma {
                if c.isWhitespace {
                    pendingSpace.append(c)
                    continue
                }
                if c != "}" && c != "]" { out.append(",") }
                out += pendingSpace
                pendingComma = false
                pendingSpace = ""
            }
            if c == "," {
                pendingComma = true
                continue
            }
            out.append(c)
            if c == "\"" { inString = true }
        }
        if pendingComma { out.append(",") }
        out += pendingSpace
        return out
    }

    // MARK: 読む

    nonisolated static func decode(_ candidate: String) -> SecretaryObject? {
        if let o = SecretaryJSON.parse(Data(candidate.utf8))?.object { return o }
        let cleaned = removingTrailingCommas(candidate)
        if cleaned != candidate, let o = SecretaryJSON.parse(Data(cleaned.utf8))?.object { return o }
        return nil
    }

    /// 決まった形として読めれば返す（say も actions も無いオブジェクトは返事と見なさない）。
    nonisolated static func reply(from candidate: String) -> AgentReply? {
        guard let o = decode(candidate) else { return nil }
        let sayValue = o["say"] ?? o["message"] ?? o["reply"]
        let actionsValue = o["actions"] ?? o["tools"] ?? o["calls"]
        // 命令1つだけを直接書いた返事（{"name":…, "args":…}）も受ける。
        let single = o["name"]?.string != nil && (o["args"] != nil || o["arguments"] != nil)
        guard sayValue != nil || actionsValue != nil || single else { return nil }

        var actions: [AgentActionCall] = []
        if single {
            if let call = action(from: o) { actions.append(call) }
        } else {
            for item in actionsValue?.array ?? [] {
                guard let obj = item.object, let call = action(from: obj) else { continue }
                actions.append(call)
            }
        }
        let say = text(of: sayValue)
        let done = o["done"]?.bool ?? (o["done"]?.string).map { $0.lowercased() == "true" } ?? actions.isEmpty
        return AgentReply(say: say, actions: actions, done: done, structured: true)
    }

    nonisolated static func action(from o: SecretaryObject) -> AgentActionCall? {
        let name = (o["name"] ?? o["action"] ?? o["tool"])?.string?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !name.isEmpty else { return nil }
        var args = (o["args"] ?? o["arguments"] ?? o["input"])?.object ?? [:]
        // 引数が JSON の文字列で来たとき。
        if args.isEmpty, let s = (o["args"] ?? o["arguments"])?.string,
           let parsed = SecretaryJSON.parse(Data(s.utf8))?.object {
            args = parsed
        }
        return AgentActionCall(name: name, args: args)
    }

    nonisolated static func text(of value: SecretaryJSON?) -> String {
        guard let value else { return "" }
        if let s = value.string { return s.trimmingCharacters(in: .whitespacesAndNewlines) }
        if let list = value.array { return list.compactMap(\.string).joined(separator: "\n") }
        return ""
    }
}
