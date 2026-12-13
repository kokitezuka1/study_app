import UIKit

/// エディタの「＋（追加）」に足す項目: 書類スキャン・写真を切り抜いて貼る・関数のグラフ。
/// エディタの本体（NoteEditorViewController）を大きく触らないよう、ここで作って insertMenuElements に足す。
@MainActor
enum EditorInsertExtras {
    static func menuElements(for editor: NoteEditorViewController) -> [UIMenuElement] {
        var items: [UIMenuElement] = []
        if DocumentScanner.isAvailable {
            items.append(UIAction(title: "書類をスキャン", subtitle: "今のページの後ろにページとして足す",
                                  image: UIImage(systemName: "doc.viewfinder")) { [weak editor] _ in
                guard let editor else { return }
                EditorInsertExtras.scanPages(into: editor)
            })
        }
        items.append(UIAction(title: "写真を切り抜いて貼る", image: UIImage(systemName: "crop")) { [weak editor] _ in
            guard let editor else { return }
            PhotoCropImport.present(from: editor) { [weak editor] data in
                editor?.insertImage(data: data)
            }
        })
        items.append(UIAction(title: "関数のグラフ", subtitle: "式を入れてグラフを貼る", image: UIImage(systemName: "function")) { [weak editor] _ in
            guard let editor else { return }
            editor.present(FunctionGraphViewController.makeSheet { [weak editor] data in
                editor?.insertImage(data: data)
            }, animated: true)
        })
        return items
    }

    /// 書類をスキャンして、今のページの後ろにページとして足す（元に戻せる）。
    static func scanPages(into editor: NoteEditorViewController) {
        guard let directory = AppServices.shared?.store.images.directory else { return }
        DocumentScanner.present(from: editor) { [weak editor] images in
            Task { @MainActor in
                let pages = await DocumentScanner.importPages(images, directory: directory)
                guard let editor else { return }
                guard !pages.isEmpty else {
                    PageImageAlerts.show(on: editor, title: "スキャンを貼れませんでした", message: "スキャンした画像を読めませんでした。")
                    return
                }
                let at = min(editor.currentPageIndex + 1, editor.document.pages.count)
                editor.changePages(actionName: "スキャンしたページの追加", focus: at) { document in
                    ScanPages.insert(pages, into: &document, at: at)
                }
            }
        }
    }
}

/// 本棚の「新規（長押し）」に足す項目: スキャンして新しいノートにする。
@MainActor
enum LibraryScanExtras {
    /// folder: 新しいノートを入れるフォルダ。open: 作ったノートを開く。
    static func menuElements(library: LibraryController, presenter: UIViewController, folder: @escaping @MainActor () -> String,
                             open: @escaping @MainActor (StudyDocument) -> Void) -> [UIMenuElement] {
        guard DocumentScanner.isAvailable else { return [] }
        return [
            UIAction(title: "スキャンして新規ノート", subtitle: "1枚が1ページになる", image: UIImage(systemName: "doc.viewfinder")) { [weak presenter] _ in
                guard let presenter else { return }
                DocumentScanner.present(from: presenter) { [weak presenter] images in
                    Task { @MainActor in
                        do {
                            if let document = try await DocumentScanner.createNote(from: images, in: folder(), library: library) {
                                open(document)
                            } else if let presenter {
                                PageImageAlerts.show(on: presenter, title: "ノートを作れませんでした", message: "スキャンした画像を読めませんでした。")
                            }
                        } catch {
                            if let presenter {
                                PageImageAlerts.show(on: presenter, title: "ノートを作れませんでした", message: FileErrorText.describe(error))
                            }
                        }
                    }
                }
            },
        ]
    }
}
