import UIKit

/// 編集画面のツールバーに置く「古典」のメニュー（古典文法・漢文の句形・参考書・学習ガイド）。
/// 編集画面は、画像と文字を貼る処理を渡すだけでよい。
@MainActor
enum KobunTools {
    /// メニューは作った時のノートの中身で決まる（学習ガイドの数）。学習ガイドが変わったら作り直す。
    /// 参考書（文法書）の項目は、どのノートでも出す。
    /// - Parameters:
    ///   - document: 今のノート（古典のノートか・学習ガイドを見るのに使う）。
    ///   - presenter: シートを出す画面（編集画面）。
    ///   - store: ノートの保存先（参考書のノート・ページの画像を探す）。
    ///   - isBusy: ペンで書いている間 true（参考書の対応表づくりを待たせる）。
    ///   - pasteImage: PNG を今見えているページの中央に貼る（編集画面の insertImage(data:)）。
    ///   - pasteText: 文字を今見えているページにテキストボックスで貼る（KobunPaste.textNote を使える）。
    ///   - deleteStudyGuide: 学習ガイドを消す（StudyGuide.removing でノートを直して保存する）。
    static func menu(
        document: StudyDocument,
        presenter: UIViewController,
        store: DocumentStore,
        isBusy: (@MainActor @Sendable () -> Bool)? = nil,
        pasteImage: @escaping @MainActor @Sendable (Data) -> Void,
        pasteText: @escaping @MainActor @Sendable (String) -> Void,
        deleteStudyGuide: (@MainActor @Sendable (String) -> Void)? = nil
    ) -> UIMenu {
        UIMenu(title: "古典", image: UIImage(systemName: "character.book.closed.ja"),
               children: items(document: document, presenter: presenter, store: store, isBusy: isBusy,
                               pasteImage: pasteImage, pasteText: pasteText, deleteStudyGuide: deleteStudyGuide))
    }

    static func items(
        document: StudyDocument,
        presenter: UIViewController,
        store: DocumentStore,
        isBusy: (@MainActor @Sendable () -> Bool)?,
        pasteImage: @escaping @MainActor @Sendable (Data) -> Void,
        pasteText: @escaping @MainActor @Sendable (String) -> Void,
        deleteStudyGuide: (@MainActor @Sendable (String) -> Void)?
    ) -> [UIMenuElement] {
        let handlers = KobunPasteHandlers(
            pasteTable: { _, image in
                if let data = image.pngData() { pasteImage(data) }
            },
            pasteText: { entry in pasteText(entry.pasteText) },
            refBookSheet: { request in
                KobunTools.refBookSheet(document: document, store: store, isBusy: isBusy, settings: false, pasteImage: pasteImage,
                             initialBookID: request.initialBookID, initialPage: request.initialPage, onPasted: request.onPasted)
            }
        )
        var dictionaries: [UIMenuElement] = KobunDictionaryKind.allCases.map { kind in
            UIAction(title: kind.title, image: UIImage(systemName: kind.symbolName)) { [weak presenter] _ in
                presenter?.present(KobunGrammarViewController.make(kind: kind, handlers: handlers), animated: true)
            }
        }
        let refBook = UIAction(title: "参考書（文法書）のページを貼る", image: UIImage(systemName: "book.pages")) { [weak presenter] _ in
            presenter?.present(refBookSheet(document: document, store: store, isBusy: isBusy, settings: false, pasteImage: pasteImage), animated: true)
        }
        let refSettings = UIAction(title: "参考書の設定", image: UIImage(systemName: "gearshape")) { [weak presenter] _ in
            presenter?.present(refBookSheet(document: document, store: store, isBusy: isBusy, settings: true, pasteImage: pasteImage), animated: true)
        }
        dictionaries.append(UIMenu(options: .displayInline, children: [refBook, refSettings]))
        let guides = StudyGuide.list(in: document)
        if !guides.isEmpty {
            let open = UIAction(title: "学習ガイド（\(guides.count)）", image: UIImage(systemName: "text.book.closed")) { [weak presenter] _ in
                presenter?.present(StudyGuideListViewController.make(document: document, onDelete: deleteStudyGuide), animated: true)
            }
            dictionaries.append(UIMenu(options: .displayInline, children: [open]))
        }
        return dictionaries
    }

    /// 古典のノートか（ノートの名前か、入っているフォルダとその親の名前に「古典」「古文」）。
    /// 編集画面が、古典のノートだけツールバーに「文法書のページを貼る」を置くときに使う。
    static func isClassical(_ document: StudyDocument) -> Bool {
        isClassicalNote(title: document.title, group: document.group)
    }

    /// 「文法書のページを貼る」（参考書のシートを開く）。編集画面のツールバーのボタンやメニューに使う。
    /// - Parameters:
    ///   - document: 今のノート（参考書の候補から外す）。
    ///   - presenter: シートを出す画面（編集画面）。弱く持つ。
    ///   - store: ノートの保存先（参考書のノート・ページの画像を探す）。
    ///   - isBusy: ペンで書いている間 true（参考書の対応表づくりを待たせる）。
    ///   - pasteImage: PNG を今見えているページの中央に貼る（編集画面の insertImage(data:)）。
    static func refBookAction(
        document: StudyDocument,
        presenter: UIViewController,
        store: DocumentStore,
        isBusy: (@MainActor @Sendable () -> Bool)? = nil,
        pasteImage: @escaping @MainActor @Sendable (Data) -> Void
    ) -> UIAction {
        UIAction(title: "文法書のページを貼る", image: UIImage(systemName: "book.pages")) { [weak presenter] _ in
            presenter?.present(refBookSheet(document: document, store: store, isBusy: isBusy, settings: false, pasteImage: pasteImage), animated: true)
        }
    }

    /// ツールバーに置くボタン（`refBookAction` を印だけのボタンにしたもの）。
    static func refBookBarButtonItem(
        document: StudyDocument,
        presenter: UIViewController,
        store: DocumentStore,
        isBusy: (@MainActor @Sendable () -> Bool)? = nil,
        pasteImage: @escaping @MainActor @Sendable (Data) -> Void
    ) -> UIBarButtonItem {
        let action = refBookAction(document: document, presenter: presenter, store: store, isBusy: isBusy, pasteImage: pasteImage)
        let item = UIBarButtonItem(title: action.title, image: action.image, primaryAction: action)
        item.accessibilityLabel = action.title
        return item
    }

    /// 参考書のシート（今のノートは候補から外す）。`initialBookID`・`initialPage` で始める本とページ、
    /// `onPasted` で貼った本とページを受け取る（文法の項目に結びつける）。
    static func refBookSheet(document: StudyDocument, store: DocumentStore, isBusy: (@MainActor @Sendable () -> Bool)?,
                             settings: Bool, pasteImage: @escaping @MainActor @Sendable (Data) -> Void,
                             initialBookID: String? = nil, initialPage: Int? = nil,
                             onPasted: (@MainActor @Sendable (String, Int) -> Void)? = nil) -> UIViewController {
        let others = store.listNotes().filter { $0.id != document.id }
        return RefBookPasteViewController.make(
            documents: others,
            sources: .notes(store),
            openSettings: settings,
            isBusy: isBusy,
            initialBookID: initialBookID,
            initialPage: initialPage,
            onPasted: onPasted,
            onPaste: { data, _ in pasteImage(data) }
        )
    }
}
