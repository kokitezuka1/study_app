import UIKit

/// PDF を読み込む前に、ほかのアプリの書き込み（注釈）があれば、線として取り込むかを聞く。
/// GoodNotes の「注釈を編集可能にして書き出す」PDF・ファイルアプリのマークアップ・PDF Expert・このアプリの
/// 「書き込みを注釈として残す」で書き出した PDF など。
@MainActor
enum PDFAnnotationImportPrompt {
    /// 選んだファイルに合わせて、読み込み方を返す。やめた時は nil。
    /// PDF が1つで、線・テキストにできる注釈がある時だけ聞く（ほかは今までどおり `.background`）。
    static func choose(for urls: [URL], presenter: UIViewController) async -> PDFInkImportMode? {
        let pdfs = urls.filter { $0.pathExtension.lowercased() == "pdf" }
        guard pdfs.count == 1, let url = pdfs.first else { return .background }
        let count = await Task.detached(priority: .userInitiated) {
            NotePDFAnnotations.convertibleCount(url: url)
        }.value
        guard count > 0 else { return .background }
        // ファイルを選ぶ画面が閉じ切るのを待つ（閉じている途中は、次の画面を出せない）。
        var waited = 0
        while presenter.presentedViewController != nil, waited < 20 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            waited += 1
        }
        let host = presenter.presentedViewController ?? presenter
        return await withCheckedContinuation { (continuation: CheckedContinuation<PDFInkImportMode?, Never>) in
            let alert = UIAlertController(
                title: "PDF に書き込みがあります（\(count)個）",
                message: "ほかのアプリで書いた線や文字を、このアプリの線・テキストとして取り込むと、消したり直したりできます。"
                    + "取り込まない時は、今までどおり背景の一部になります。",
                preferredStyle: .alert
            )
            let editable = UIAlertAction(title: "書き込みを線として取り込む", style: .default) { _ in
                continuation.resume(returning: .editable)
            }
            alert.addAction(editable)
            alert.addAction(UIAlertAction(title: "背景のまま取り込む", style: .default) { _ in
                continuation.resume(returning: .background)
            })
            alert.addAction(UIAlertAction(title: "キャンセル", style: .cancel) { _ in
                continuation.resume(returning: nil)
            })
            alert.preferredAction = editable
            host.present(alert, animated: true)
        }
    }
}
