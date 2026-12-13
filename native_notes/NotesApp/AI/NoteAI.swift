import Foundation
import UIKit

// ノートの AI 機能の入口（編集画面から呼ぶ）。
//
// 編集画面（NoteEditorViewController）が NoteAIHost になり、下の make… で画面を作って出す。
// つなぎ方は README の「段3-AI: ノートへの質問・AIで書き換え・翻訳・手書き認識」を参照。

/// AI の画面が、開いているノートとやり取りするための口（編集画面が持つ）。
@MainActor
protocol NoteAIHost: AnyObject, Sendable {
    /// いま開いているノート。
    var aiDocument: StudyDocument { get }
    /// いま見ているページ（0から）。
    var aiCurrentPageIndex: Int { get }
    /// ページの文字の配置（ノート内検索と同じもの）。無ければ文字の配置なしで頼む。
    var aiTextIndex: PageTextIndex? { get }
    /// AI に送るページの絵を作るもの（画像・PDF の場所）。
    var aiImageRenderer: AIPageImageRenderer { get }
    /// テンプレートの背景画像を書く場所（Documents/notes/images）。
    var aiImageDirectory: URL? { get }

    /// チャットの履歴を保存する（ノートの `chat`。元に戻す履歴には入れない）。
    func aiSaveChatHistory(_ messages: [AIChatMessage])
    /// ノートを書き換える。編集画面の「元に戻す」1回で戻せるようにまとめる（actionName はその名前）。
    func aiApplyDocumentChange(actionName: String, _ change: (inout StudyDocument) -> Void)
    /// ノート名を変える（AI の rename_note）。
    func aiRename(to title: String)
    /// 直前の AI の編集を元に戻す。その後に編集していて戻せなければ false。
    func aiUndoLastEdit(actionName: String) -> Bool
    /// AI が作ったカードを単語帳に入れる。入れた枚数を返す。
    func aiAddCards(_ cards: [AIChatCardDraft], document: StudyDocument) async throws -> Int
    /// AI が作った問題を入れる。入れた問題の数を返す。
    func aiAddProblems(_ sets: [AIChatProblemSet], document: StudyDocument) async throws -> Int
}

extension NoteAIHost {
    func aiAddCards(_ cards: [AIChatCardDraft], document: StudyDocument) async throws -> Int {
        throw AIError.failed("カードの追加はまだこのアプリにつながっていません")
    }

    func aiAddProblems(_ sets: [AIChatProblemSet], document: StudyDocument) async throws -> Int {
        throw AIError.failed("問題の追加はまだこのアプリにつながっていません")
    }
}

/// 画面の入口。
@MainActor
enum NoteAI {
    /// AI の編集を「元に戻す」に積むときの名前（aiUndoLastEdit で見分ける）。
    static let editActionName = "AIの編集"

    /// 「ノートへの質問」のチャット（ナビゲーションつき。シートでも横の枠でも出せる）。
    static func makeChat(host: NoteAIHost, editMode: Bool = false, draft: String? = nil) -> UINavigationController {
        let chat = AIChatViewController(host: host, mode: editMode ? .edit : .ask, draft: draft)
        let navigation = UINavigationController(rootViewController: chat)
        navigation.modalPresentationStyle = .pageSheet
        if let sheet = navigation.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = false
        }
        return navigation
    }

    /// 「AIで書き換え」: 選んだテキストボックスを AI に直してもらう（編集の会話を、その箱を指した書き出しで開く）。
    static func makeRewrite(host: NoteAIHost, textNoteID: String, pageID: String) -> UINavigationController {
        let document = host.aiDocument
        let pageIndex = document.pages.firstIndex { $0.id == pageID } ?? host.aiCurrentPageIndex
        let chat = AIChatViewController(host: host, mode: .edit, draft: nil)
        chat.focusPageIndex = pageIndex
        let context = NoteAIContext.build(document: document, layouts: [:], current: pageIndex)
        if let label = context.texts.first(where: { $0.value.itemID == textNoteID })?.key,
           let note = document.pages[pageIndex].textNotes.first(where: { $0.id == textNoteID }) {
            chat.initialDraft = "\(label)（「\(NoteAIContext.short(note.text, 16))」）を、"
        }
        let navigation = UINavigationController(rootViewController: chat)
        if let sheet = navigation.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        return navigation
    }

    /// 選んだ文章の翻訳（シート）。
    static func makeTranslation(text: String) -> UINavigationController {
        // 訳した英単語は「調べた英単語」にも入れる（今のアプリの _translateTextSelection と同じ）。
        StudyLogStore.shared.recordLookup(text, context: text)
        return wrapSheet(AITranslationViewController(title: "翻訳", source: .text(text), initialTarget: AITranslationService.target(for: text)))
    }

    /// ページの翻訳（シート）。ocrText は端末で読み取った文字（あれば）。
    static func makePageTranslation(host: NoteAIHost, pageIndex: Int) -> UINavigationController? {
        let document = host.aiDocument
        guard document.pages.indices.contains(pageIndex) else { return nil }
        let page = document.pages[pageIndex]
        let ocr = host.aiTextIndex?.cached(page)?.fullText ?? page.extractedText ?? ""
        let controller = AITranslationViewController(
            title: "\(pageIndex + 1)ページを翻訳",
            source: .page(page, host.aiImageRenderer, ocr),
            initialTarget: AITranslationService.target(for: ocr)
        )
        return wrapSheet(controller)
    }

    /// 自宅サーバー（AI）の設定。
    static func makeSettings() -> UINavigationController {
        let navigation = UINavigationController(rootViewController: AISettingsViewController())
        navigation.modalPresentationStyle = .formSheet
        return navigation
    }

    /// 横に出す「学習アシスタント」（チャットと、ほかの AI の画面のタブ）。
    static func makeSidebar(host: NoteAIHost, extraTabs: [AISidebarTab] = [], onClose: (() -> Void)? = nil) -> UIViewController {
        AISidebarViewController(host: host, extraTabs: extraTabs, onClose: onClose)
    }

    private static func wrapSheet(_ controller: UIViewController) -> UINavigationController {
        let navigation = UINavigationController(rootViewController: controller)
        if let sheet = navigation.sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
        return navigation
    }

    /// 選んだ手書きを読んで、テキストボックスに置き換える（今のアプリの「文字に変換」）。
    /// 読めたら host のノートを書き換え（元に戻せる）、completion に結果を返す。
    static func convertHandwriting(host: NoteAIHost, pageID: String, strokeIDs: Set<String>, completion: @escaping @MainActor @Sendable (Bool) -> Void) {
        guard let page = host.aiDocument.pages.first(where: { $0.id == pageID }) else {
            completion(false)
            return
        }
        let strokes = page.strokes.filter { strokeIDs.contains($0.id) && !$0.isMarker }
        guard !strokes.isEmpty else {
            completion(false)
            return
        }
        HandwritingRecognizer.recognizeInBackground(strokes: strokes) { [weak host] text in
            guard let host, let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                completion(false)
                return
            }
            var converted = false
            host.aiApplyDocumentChange(actionName: "文字に変換") { document in
                guard let index = document.pages.firstIndex(where: { $0.id == pageID }) else { return }
                converted = HandwritingConversion.apply(to: &document.pages[index], strokeIDs: strokeIDs, text: text) != nil
            }
            completion(converted)
        }
    }
}
