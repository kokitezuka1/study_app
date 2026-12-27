import CoreShims

/// どの命令を家のサーバーで動かし、どれを今までどおり端末（アプリ）に任せるか。
///
/// 端末に任せるもの:
/// - 端末の画面・声・記録が要るもの（open・screen_read・explain_*・activity_log・sync_now・figure_add）
/// - ノートのほかのデータ（単語カード・予定・目標・フォルダの色・録音）と、PDF を読むもの
/// - **ページを消すもの**（page_delete と、足したページを外す「戻す」）。ページを消すと、そのページごと無くなる。
///   つながっていない iPad でそのページに書いていた線は、まだサーバーに届いていないので、サーバーからは見えない。
///   端末で動かせば、その線を見てから決められる。
enum ServerPolicy {
    enum Decision: Equatable {
        case run
        /// 端末に任せる（理由）。
        case device(String)
    }

    static let reads: Set<String> = [
        "notes_list", "note_read", "notes_search", "page_read", "note_outline_read", "toc_read", "note_export_text",
        "vocab_list", "read_many", "page_image", "devices_list",
    ]
    static let writes: Set<String> = [
        "note_create", "note_rename", "note_move", "note_set_subject", "note_trash", "note_restore", "note_favorite",
        "note_set_binding",
        "page_add", "page_duplicate", "page_move", "page_set_template", "page_reset_background", "page_clear_ink", "ink_delete",
        "text_add", "text_edit", "text_delete", "text_style",
        "image_add", "image_move", "image_delete", "sticker_add", "sticker_set", "sticker_delete",
        "outline_add", "outline_rename", "outline_delete",
        "toc_add", "toc_rename", "toc_delete", "toc_merge", "toc_generate",
        "vocab_add", "vocab_delete",
        "batch", "restore_snapshot",
    ]
    /// ノートを指さずに、たくさんのノートを見る命令。
    static func readsManyNotes(_ action: String) -> Bool { ["notes_list", "notes_search", "vocab_list", "read_many"].contains(action) }

    /// サーバーで戻せる控えの種類。
    static let snapshotKinds: Set<String> = [
        "doc", "page", "pageOrder", "item", "outline", "pageFields", "pageList", "vocabItem", "toc",
    ]

    /// 命令の名前と、中の手順だけで決まる分。
    static func decide(_ action: String, _ args: SecretaryObject) -> Decision {
        guard reads.contains(action) || writes.contains(action) else {
            return .device("\(action) は、アプリの画面か、ノートのほかのデータが要ります")
        }
        if action == "batch" || action == "read_many" {
            for step in args["steps"]?.array ?? [] {
                let name = step["action"]?.string ?? ""
                if name == "restore_snapshot" { return .device("まとめて実行の中の「戻す」は、端末で確かめます") }
                if name == "batch" || name == "read_many" { continue } // 命令のほうが断る
                if case .device(let why) = decide(name, step["args"]?.object ?? [:]) { return .device(why) }
            }
        }
        if action == "page_image", (args["note"]?.string ?? "").isEmpty { return .device("今開いているページは、端末でしか分かりません") }
        return .run
    }

    /// 控えを戻すと何が起きるかで決まる分。pageExists は、そのページが今あるか。
    static func decideRestore(_ snapshot: SecretaryObject, pageExists: (String, String) -> Bool) -> Decision {
        for part in snapshot["parts"]?.array ?? [] {
            let kind = part["t"]?.string ?? ""
            guard snapshotKinds.contains(kind) else { return .device("ノートのほかのデータ（\(kind)）を戻します") }
            if kind == "page", part["exists"]?.bool != true,
               pageExists(part["note"]?.string ?? "", part["id"]?.string ?? "") {
                return .device("足したページを外すのは、端末の書き込みを確かめてからにします")
            }
        }
        return .run
    }
}
