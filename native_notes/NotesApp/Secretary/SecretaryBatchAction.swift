import Foundation

/// いくつかの命令を、書いた順に、確認のカード1枚でまとめて実行する命令（`batch`）。
///
/// - 手順ごとに命令の下ごしらえをして、触るものの控えを1つの控え（token = この命令の id）に足しながら書く。
///   控えは「後ろの手順から戻す」順（order = reverse）なので、「戻す」1回で全部の手順が元に戻る。
/// - 途中の手順で止まったら、そこで止める（あとの手順は実行しない）。どの手順で止まったかを結果に書き、
///   そこまでに変えたものを戻す控えの token も添える。
/// - 手順の中で作るものの id は「<この命令の id>-s<手順の番号>-<連番>」になる（例: 1番目の note_create が作るノートは
///   `<id>-s1-1`）。あとの手順で、前の手順が作ったものを指せる。
/// - まとめて実行の中に、まとめて実行と、端末の指定が要る命令（open）は入れられない。
enum SecretaryBatchAction {
    static let name = "batch"
    static let maxSteps = 50

    static var definition: SecretaryActionDefinition {
        SecretaryActionDefinition(
            name: name,
            description: "いくつかの命令を書いた順にまとめて実行する（確認は1回、戻すのも1回。途中で失敗したらそこで止める。手順の中で作るものの id は <命令id>-s<手順>-<連番>）",
            args: [
                "steps": .array("手順の配列（[{action, args}]。\(maxSteps)個まで。batch と open は入れられない）", required: true),
            ],
            confirmTitle: "まとめて実行する",
            destructive: true
        )
    }

    /// 他の命令がそろった表に、まとめて実行を足す。
    @MainActor
    static func install(into registry: inout SecretaryActionRegistry) {
        let inner = registry
        let handler: SecretaryActionHandler = { c, a in try await plan(c, a, registry: inner) }
        registry.add([definition], [name: handler])
    }

    struct Step {
        var index: Int
        var name: String
        var args: SecretaryObject
        var definition: SecretaryActionDefinition
        var handler: SecretaryActionHandler
    }

    /// 手順を読む（命令の名前・引数の型をここで確かめる）。
    @MainActor
    static func steps(_ a: SecretaryObject, registry: SecretaryActionRegistry) throws -> [Step] {
        let raw = a["steps"]?.array ?? []
        if raw.isEmpty { throw SecretaryActionError("手順がありません") }
        if raw.count > maxSteps { throw SecretaryActionError("手順は \(maxSteps) 個までです（\(raw.count) 個）") }
        var out: [Step] = []
        for (i, item) in raw.enumerated() {
            let n = i + 1
            guard let o = item.object, let action = o["action"]?.string, !action.isEmpty else {
                throw SecretaryActionError("手順 \(n): {action, args} の形にしてください")
            }
            if action == name { throw SecretaryActionError("手順 \(n): まとめて実行の中に batch は入れられません") }
            guard let def = registry.definition(action), let handler = registry.handlers[action] else {
                throw SecretaryActionError("手順 \(n): 知らない命令です: \(action)")
            }
            if def.needsDevice { throw SecretaryActionError("手順 \(n): \(action) は端末の指定が要るので、まとめて実行には入れられません") }
            let args = o["args"]?.object ?? [:]
            do {
                try def.validate(args)
            } catch let e as SecretaryActionError {
                throw SecretaryActionError("手順 \(n)（\(action)）: \(e.message)")
            }
            out.append(Step(index: i, name: action, args: args, definition: def, handler: handler))
        }
        return out
    }

    @MainActor
    static func subContext(_ c: SecretaryActionContext, _ step: Int) -> SecretaryActionContext {
        let sub = SecretaryActionContext(repo: c.repo, cmdID: "\(c.cmdID)-s\(step + 1)", now: c.now, center: c.center,
                                         resources: c.resources, progressKey: c.progressKey)
        sub.onProgress = c.onProgress
        return sub
    }

    @MainActor
    static func plan(_ c: SecretaryActionContext, _ a: SecretaryObject, registry: SecretaryActionRegistry) async throws -> SecretaryActionPlan {
        let list = try steps(a, registry: registry)
        // カードの説明: 手順ごとの説明（前の手順の結果しだいの手順は、実行の時に確かめる）。
        var lines: [String] = []
        for s in list {
            let title = s.definition.confirmTitle ?? s.definition.description
            var line = "\(s.index + 1). \(title)"
            do {
                let p = try await s.handler(subContext(c, s.index), s.args)
                if !p.detail.isEmpty { line += "：\(p.detail)" }
            } catch let e as SecretaryActionError {
                // 前の手順が作るものを指していると、今はまだ見つからない。実行の時にもう一度確かめる。
                line += "（今は確かめられません: \(e.message)。実行の時に確かめます）"
            } catch {
                line += "（実行の時に確かめます）"
            }
            if s.definition.destructive { line += "【消す・外す】" }
            lines.append(line)
        }
        let detail = "\(list.count) 個の手順を順に実行します（戻すのは1回で全部）\n" + lines.joined(separator: "\n")

        return SecretaryActionPlan(capture: [], detail: detail, snapshotOrder: "reverse") {
            try await run(c, list)
        }
    }

    @MainActor
    static func run(_ c: SecretaryActionContext, _ list: [Step]) async throws -> SecretaryActionOutcome {
        let writes = list.contains { !$0.definition.readOnly }
        guard let center = c.center else {
            if writes { throw SecretaryActionError("戻すための控えを書けないので、まとめて実行できません") }
            return try await runWithoutSnapshot(c, list)
        }
        let token = c.cmdID
        var parts: [SecretaryJSON] = []
        var seen = Set<String>()
        var results: [SecretaryJSON] = []
        var written = false

        func failure(_ s: Step, _ message: String) -> SecretaryActionError {
            let done = s.index
            let undo = written ? token : nil
            var text = "手順 \(s.index + 1)（\(s.name)）で止まりました: \(message)"
            if done > 0 { text += "。それより前の \(done) 個の手順は実行済みです" + (undo != nil ? "（戻せます）" : "") }
            var stepResults = results
            stepResults.append(["step": .number(Double(s.index + 1)), "action": .string(s.name), "ok": false, "error": .string(message)])
            return SecretaryActionError(text, snapshotToken: undo,
                                        data: ["failedStep": .number(Double(s.index + 1)), "steps": .array(stepResults)])
        }

        for s in list {
            c.progress("手順 \(s.index + 1)/\(list.count): \(s.definition.confirmTitle ?? s.name)", done: s.index, total: list.count)
            let sub = subContext(c, s.index)
            let p: SecretaryActionPlan
            do {
                p = try await s.handler(sub, s.args)
            } catch let e as SecretaryActionError {
                throw failure(s, e.message)
            } catch {
                throw failure(s, "\(error)")
            }
            if !s.definition.readOnly && !p.capture.isEmpty {
                do {
                    var added = false
                    for d in p.capture {
                        let key = SecretaryJSON.object(d).fingerprint
                        if seen.contains(key) { continue }
                        var part = try SecretarySnapshots.capture(d, repo: c.repo, resources: c.resources)
                        part["_d"] = .object(d)
                        parts.append(.object(part))
                        seen.insert(key)
                        added = true
                    }
                    if added {
                        try await center.storeSnapshot(token: token, action: name, parts: parts, order: "reverse")
                        written = true
                    }
                } catch let e as SecretaryActionError {
                    throw failure(s, e.message)
                } catch {
                    throw failure(s, "\(error)")
                }
            }
            do {
                let outcome = try await p.run()
                var row: SecretaryObject = ["step": .number(Double(s.index + 1)), "action": .string(s.name), "ok": true,
                                            "summary": .string(outcome.summary)]
                if let data = outcome.data { row["data"] = .object(data) }
                results.append(.object(row))
            } catch let e as SecretaryActionError {
                throw failure(s, e.message)
            } catch {
                throw failure(s, "\(error)")
            }
        }
        return SecretaryActionOutcome("\(list.count) 個の手順をまとめて実行しました",
                                      data: ["steps": .array(results)], snapshotToken: written ? token : nil)
    }

    /// 読むだけの手順しかないとき（控えが要らない）。
    @MainActor
    static func runWithoutSnapshot(_ c: SecretaryActionContext, _ list: [Step]) async throws -> SecretaryActionOutcome {
        var results: [SecretaryJSON] = []
        for s in list {
            c.progress("手順 \(s.index + 1)/\(list.count): \(s.definition.confirmTitle ?? s.name)", done: s.index, total: list.count)
            do {
                let outcome = try await s.handler(subContext(c, s.index), s.args).run()
                var row: SecretaryObject = ["step": .number(Double(s.index + 1)), "action": .string(s.name), "ok": true,
                                            "summary": .string(outcome.summary)]
                if let data = outcome.data { row["data"] = .object(data) }
                results.append(.object(row))
            } catch let e as SecretaryActionError {
                throw SecretaryActionError("手順 \(s.index + 1)（\(s.name)）で止まりました: \(e.message)",
                                           data: ["failedStep": .number(Double(s.index + 1)), "steps": .array(results)])
            }
        }
        return SecretaryActionOutcome("\(list.count) 個の手順をまとめて実行しました", data: ["steps": .array(results)])
    }
}
