import UIKit

/// 一覧・サイドバー・検索などから、ほかの画面を開く時の共通の手順。
@MainActor
enum AppNavigation {
    /// ノートを開く（ロックしてあれば Face ID などで確かめてから）。ページの番号か id があればそこへ。
    static func openNote(
        id: String,
        store: DocumentStore,
        in navigation: UINavigationController?,
        pageIndex: Int? = nil,
        pageID: String? = nil
    ) {
        guard let navigation, let document = try? store.load(id: id) else { return }
        NoteLockFlow.openIfAllowed(noteID: id, presenter: navigation) { [weak navigation] in
            guard let navigation else { return }
            let editor = NoteEditorViewController(store: store, document: document)
            navigation.pushViewController(editor, animated: true)
            let index = pageIndex ?? pageID.flatMap { pid in document.pages.firstIndex { $0.id == pid } }
            if let index {
                // 編集画面が並べ終わってから動かす。1ページ目でも動かす（前に見ていたページへ戻す動き
                // ＝ Editor/LastPageMemory.swift より、頼まれたページを先にする）。
                DispatchQueue.main.async { editor.scrollToPage(at: index, animated: false) }
            }
        }
    }

    /// 単語帳の一覧（苦手の記録からノートを開けるようにつなぐ）。
    static func makeDecks(cards: CardLibrary, store: DocumentStore) -> DecksViewController {
        let decks = DecksViewController(library: cards)
        decks.noteStore = store
        decks.onOpenNote = { [weak decks] noteID, pageID in
            openNote(id: noteID, store: store, in: decks?.navigationController, pageID: pageID)
        }
        return decks
    }

    /// アプリ全体の検索（シート）。
    static func presentGlobalSearch(from presenter: UIViewController, store: DocumentStore, cards: CardLibrary?,
                                    navigation: UINavigationController?, query: String? = nil) {
        let search = GlobalSearchViewController.makeNavigation(
            store: store,
            cards: cards,
            query: query,
            open: { [weak presenter, weak navigation] noteID, pageIndex in
                let nav = navigation
                guard let presenter else { return }
                presenter.dismiss(animated: true) {
                    openNote(id: noteID, store: store, in: nav, pageIndex: pageIndex)
                }
            },
            openCard: { [weak presenter, weak navigation] deckID, _ in
                let nav = navigation
                guard let cards, let presenter else { return }
                presenter.dismiss(animated: true) {
                    nav?.pushViewController(DeckViewController(library: cards, deckID: deckID), animated: true)
                }
            }
        )
        presenter.present(search, animated: true)
    }

    /// 学習マネージャー（予定・問題・受講予定表・目標）。
    static func presentAgenda(from presenter: UIViewController) {
        guard let agenda = AppServices.shared?.agenda else { return }
        presenter.present(agenda.makeRootViewController(showsDoneButton: true), animated: true)
    }

    /// 学習マネージャーの中の画面（問題・受講予定表・目標の日）。
    enum AgendaPage {
        case assignments
        case sapuri
        case goals
    }

    /// 学習マネージャーを開き、その上にページを積んで出す（戻ると今日の予定）。
    static func presentAgenda(_ page: AgendaPage, from presenter: UIViewController) {
        guard let hub = AppServices.shared?.agenda else { return }
        let navigation = hub.makeRootViewController(showsDoneButton: true)
        let pushed: UIViewController
        switch page {
        case .assignments: pushed = hub.makeAssignmentsViewController()
        case .sapuri: pushed = hub.makeSapuriViewController()
        case .goals: pushed = hub.makeGoalsViewController()
        }
        navigation.pushViewController(pushed, animated: false)
        presenter.present(navigation, animated: true)
    }

    /// 学習マネージャーを開き、すぐ「予定を作り直す」の入力を出す（ホームの知らせの「予定を作り直す」。今のアプリの rebuildOnOpen）。
    static func presentAgendaRegenerating(from presenter: UIViewController) {
        guard let hub = AppServices.shared?.agenda else { return }
        let navigation = hub.makeRootViewController(showsDoneButton: true)
        (navigation.viewControllers.first as? AgendaViewController)?.asksRegenerateOnAppear = true
        presenter.present(navigation, animated: true)
    }

    /// 設定（テーマ・通知・接続など）。
    static func presentSettings(from presenter: UIViewController) {
        presenter.present(SettingsViewController.make(), animated: true)
    }
}
