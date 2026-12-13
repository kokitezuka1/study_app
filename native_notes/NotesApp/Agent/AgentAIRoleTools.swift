import Foundation

// エージェントから、ノートアプリの中の「解説役」（NoteAIChatService）と「編集役」（NoteAIEditor）を呼ぶ命令。
//
// - explain_page（読むだけ）: 1ページを解説役に読ませ、答えの文を返す。どの権限のモードでも動く。
// - rewrite_page（変更）: 1ページを編集役に直させる。ほかの変更の命令と同じく、権限のモードに従って確かめ、
//   実行の直前に控え（ページの文字・付箋・アウトライン）を取るので、履歴からいつでも戻せる。
//   AI に頼むのは本人が「実行」を押したあとだけ（下ごしらえは2回呼ばれるので、そこでは頼まない）。
// 送り先・合言葉・証明書は、どちらも AI の設定（AISettingsStore.load。空の欄は共通の設定・組み込みの値）。

enum AgentAIRoleTools {
    /// 編集役の変更のうち、1ページの中で入れるもの（ページの増減・カード・問題・ノート名は入れない）。
    /// 暗記マーカー・付箋は文字の配置が要るので、エージェントからは入れない（入れても飛ばされる）。
    nonisolated static let pageOpKinds: Set<String> = ["add_text", "edit_text", "delete", "outline"]
    /// 解説の答えを結果に入れる長さの上限（エージェントの次の番に渡る）。
    nonisolated static let answerLimit = 2000

    static var definitions: [SecretaryActionDefinition] {
        [
            SecretaryActionDefinition(
                name: "explain_page",
                description: "ノートの1ページを、ノートアプリの解説役（AI）に読ませて解説してもらう（ページの絵も見る）。答えの文が返る",
                args: [
                    "note": .string(SecretaryStandardActions.noteArg, required: true),
                    "page": .any(SecretaryStandardActions.pageArg, required: true),
                    "question": .string("解説役に聞くこと（省略なら「このページの内容をわかりやすく解説して」）"),
                ],
                readOnly: true),
            SecretaryActionDefinition(
                name: "rewrite_page",
                description: "ノートの1ページを、ノートアプリの編集役（AI）に指示どおり直してもらう"
                    + "（テキストの書き足し・書き換え・削除、アウトライン。履歴から戻せる）",
                args: [
                    "note": .string(SecretaryStandardActions.noteArg, required: true),
                    "page": .any(SecretaryStandardActions.pageArg, required: true),
                    "instruction": .string("どう直すか（例: 誤字を直して、要点を3行で書き足して）", required: true),
                ],
                confirmTitle: "AIでページを書き換える"),
        ]
    }

    @MainActor
    static func handlers() -> [String: SecretaryActionHandler] {
        var table: [String: SecretaryActionHandler] = [:]

        table["explain_page"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let target = try SecretaryStandardActions.resolvePage(doc, a["page"])
            let asked = (a.secString("question") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let question = asked.isEmpty ? "このページの内容をわかりやすく解説してください。" : asked
            let number = target.index + 1
            return SecretaryActionPlan(detail: "\(number)ページ目") {
                let client = AIClient()
                guard client.settings.hasAI else { throw AIError.notConfigured }
                guard let renderer = pageRenderer(noteID: doc.id) else {
                    throw SecretaryActionError("ページの絵を作れませんでした")
                }
                c.progress("\(number)ページ目を解説役が読んでいます")
                let service = NoteAIChatService(client: client, renderer: renderer)
                let answer = try await service.ask(document: doc, history: [], question: question,
                                                   pages: target.index..<(target.index + 1), fresh: true,
                                                   onPartial: { _ in })
                guard let answer else { throw SecretaryActionError("解説役から答えがありませんでした") }
                if NoteAIChatService.isEditRedirect(answer) {
                    throw SecretaryActionError("解説ではなく編集の依頼でした（rewrite_page を使ってください）")
                }
                return SecretaryActionOutcome(
                    "\(number)ページ目の解説: \(NoteAIContext.short(answer, 60))",
                    data: ["page": .number(Double(number)), "answer": .string(AgentPrompt.clip(answer, answerLimit))]
                )
            }
        }

        table["rewrite_page"] = { c, a in
            let doc = try c.doc(a.secString("note"))
            let target = try SecretaryStandardActions.resolvePage(doc, a["page"])
            let instruction = (a.secString("instruction") ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if instruction.isEmpty { throw SecretaryActionError("どう直すか（instruction）が空です") }
            let number = target.index + 1
            let pageID = target.page.id
            let capture: [SecretaryObject] = [
                SecretaryMoreActions.pageListCapture(doc.id, pageID, "textNotes"),
                SecretaryMoreActions.pageListCapture(doc.id, pageID, "stickers"),
                ["t": "outline", "note": .string(doc.id)],
            ]
            let detail = "\(number)ページ目を、指示「\(NoteAIContext.short(instruction, 40))」で AI が直します（履歴から戻せます）"
            return SecretaryActionPlan(capture: capture, detail: detail) {
                let client = AIClient()
                guard client.settings.hasAI else { throw AIError.notConfigured }
                // 実行の時の中身で頼む（確認を待つ間に変わっていても、今の中身を直す）。
                let current = try c.doc(doc.id)
                guard let index = current.pages.firstIndex(where: { $0.id == pageID }) else {
                    throw SecretaryActionError("ページが見つかりません: \(pageID)")
                }
                c.progress("\(index + 1)ページ目を編集役が直しています")
                let context = NoteAIContext.build(document: current, layouts: [:], current: index)
                let question = "\(index + 1)ページ目だけを直してください。ほかのページは変えないでください。\n指示: \(instruction)"
                let proposal = try await NoteAIEditor(client: client).ask(context: context, history: [], question: question)
                let ops = pageOps(proposal.ops, pageNumber: index + 1, context: context)
                guard !ops.isEmpty else {
                    let reply = proposal.reply.isEmpty ? "変える所はありませんでした" : proposal.reply
                    return SecretaryActionOutcome("\(index + 1)ページ目は変えませんでした（\(NoteAIContext.short(reply, 60))）",
                                                  data: ["reply": .string(reply), "changed": .number(0)])
                }
                var result = NoteEditApplyOutcome()
                let now = c.now
                try c.edit(current.id) { d in
                    result = NoteEditApplier.apply(ops, context: context, to: &d, now: now)
                }
                var data: SecretaryObject = [
                    "changed": .number(Double(result.count)),
                    "changes": .array(ops.map { SecretaryJSON.string($0.describe(context)) }),
                ]
                if !proposal.reply.isEmpty { data["reply"] = .string(proposal.reply) }
                if !result.skipped.isEmpty { data["skipped"] = .array(result.skipped.map { SecretaryJSON.string($0) }) }
                return SecretaryActionOutcome("\(index + 1)ページ目を AI が直しました（\(result.count)件）", data: data)
            }
        }
        return table
    }

    /// 編集役の変更から、そのページの中で入れるものだけを残す（純粋な部分。テストする）。
    nonisolated static func pageOps(_ ops: [NoteEditOp], pageNumber: Int, context: NoteAIContext) -> [NoteEditOp] {
        ops.filter { pageOpKinds.contains($0.op) && $0.pageNumber(context) == pageNumber }
    }

    /// ページの絵を作る道具（エージェントの「ページを見る」と同じ置き場所）。
    @MainActor
    static func pageRenderer(noteID: String) -> AIPageImageRenderer? {
        guard let store = AppServices.shared?.store else { return nil }
        return AIPageImageRenderer(
            imageDirectory: store.images.directory,
            pdfURL: store.pdfURL(noteID: noteID),
            pageMapURL: store.pageMapURL(noteID: noteID)
        )
    }

    /// エージェントの命令の表（秘書の命令に、解説役・編集役を呼ぶ命令を足したもの）。
    @MainActor
    static func registry() -> SecretaryActionRegistry {
        var registry = SecretaryActionRegistry.standard()
        registry.add(definitions, handlers())
        return registry
    }
}
