# ノート試作（段1）

プリントノートのノート機能だけを Swift + UIKit で作り直した試作。今のアプリ（`study_app/`）には触らない。
仕様は `SPEC.md`（この README は作り方と、ファイルの役割だけ）。

## 作り方

```sh
cd native_notes
/opt/homebrew/bin/xcodegen generate          # PrintNoteNotes.xcodeproj を作る（生成物なので git に入れない）
xcodebuild test -scheme PrintNoteNotes \
  -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5)' \
  -derivedDataPath ./DerivedData CODE_SIGNING_ALLOWED=NO
```

UI テストのスクリーンショットを残すときは、`TEST_RUNNER_SCREENSHOT_OUT_DIR=$PWD/screenshots` を付ける。

## ファイルの役割

- `project.yml` … XcodeGen の設定（アプリ・単体テスト・UI テストの3つ）。
- `NotesApp/PrintNoteNotesApp.swift` … アプリの入口（SwiftUI の外枠）と、UIKit の一覧を載せる部分。
- `NotesApp/Model/InkModel.swift` … `Stroke` / `StudyPage` / `StudyDocument`。Dart 版（`models.dart`）と同じキー名・同じ形の JSON。
- `NotesApp/Model/NoteJSON.swift` … JSON の読み書き（日付は Dart の `toIso8601String` と合う形）。
- `NotesApp/Model/DocumentStore.swift` … `Documents/notes/<id>.json` の保存。変更から0.5秒後にまとめて書き、JSON を作って書くのは裏のキュー。
- `NotesApp/Canvas/InkBridge.swift` … `Stroke` と PencilKit の `PKStroke` / `PKDrawing` の相互変換。線の id は、色・太さ・点が同じ線に前の id を引き継がせる。
- `NotesApp/Canvas/PageCanvasView.swift` … 1ページの枠。見えている間だけ `PKCanvasView`（`InkCanvasView`）を載せ、外れたら外す。元に戻す対象になったページは外さない。
- `NotesApp/Editor/NoteEditorViewController.swift` … 編集画面（ツールバー、ページの縦並び、拡大縮小、見えているページの管理、全ページで1つの元に戻す履歴、Pencil のダブルタップ・スクイーズ）。
- `NotesApp/List/NotesListViewController.swift` … ノートの一覧（新規・開く・名前の変更・削除）。
- `Tests/` … 単体テスト（JSON の形、保存の0.5秒、PencilKit との往復）。
- `UITests/NoteDrawingUITests.swift` … 新規作成→線を3本→元に戻す、ページをまたいだ元に戻す、右向きの横ドラッグ、曲線（スクリーンショット用）。
- `screenshots/` … UI テストの結果のスクリーンショット。

## テスト専用の切り替え（DEBUG ビルドだけ）

- 起動引数 `-UITestTempStore` … 保存先を空の一時フォルダにする。
- 起動引数 `-UITestFingerInk` … 指のドラッグをペンの線として扱い、スクロールを止める。シミュレーターは Apple Pencil を出せないため。

## 段1でまだ無いもの・既知の問題

- 描く線は PencilKit（`PKCanvasView`）で描く。線のなめらかさ・書き終わりの切り替え・消しゴムは Apple の標準どおり。
- 筆圧による太さの変化、マーカー（読み書きだけ保つ）、図形、画像、テキストは作っていない。
- PencilKit に移したことで、次のものは今の保存の形とは完全には一致しない（書き出すと失われる）:
  - `shape`（図形の種類）と `k`（ペンの種類）: PencilKit の線に持たせられないため、書き出すと消える。段1では作らないので、今の使い方では問題にならない。段2で読み込む時は別に持つ必要がある。
  - 筆圧（`prs`）: PencilKit が持つ `force` の値をそのまま書く（0〜1 に正規化していない）。Pencil の生の値が入るので、Dart 版の使い方とは合わないかもしれない。
  - 消しゴムの跡（`mask`）: 消しゴムで分かれた線は、分かれた先ごとに新しい id になる。
  - 線の id: 色・太さ・点が同じ線だけ前の id を引き継ぐ。同じ形の線を消して描き直すと id が変わる。
- 元に戻す／やり直しは PencilKit の履歴を全ページで1つ共有している。読み込みだけの操作は履歴に入らない。
- 画面の外にあるページのキャンバスは外している（描いた後に元に戻す対象になったページは外さない）。
- 拡大は外側のスクロールビューの transform ではなく、ページの枠を実際の大きさで並べ直し、各 `PKCanvasView` の `zoomScale` で描かせる（拡大中の一時的な見た目だけ transform）。拡大が止まったら確定する。シミュレーターでは3倍の拡大で線の太さと縁を確認したが、実機でも要確認。
- 今のアプリのノートを読み込むのは段2以降。今の形にないキー（`ink` など）は読んでも捨てる。

## 段2a: 投げ縄と定規

- 投げ縄（`PKLassoTool`）はツールバーの投げ縄ボタン。囲んだ線の移動・コピー・削除は PencilKit の標準の操作。
- 定規はツールバーの定規ボタンで入れ・切り（`PKCanvasView.isRulerActive`。道具は変えない）。
- 注意: 投げ縄で動かした線は位置（形）が変わるので、書き出すと新しい id になる。消して描き直した線も同じ。囲んで動かす操作は XCUITest では作れないので、実機・シミュレーターで手作業で確かめる。

## 段2b: 画像

- ツールバーの画像ボタン（写真・ファイル・カメラ）で貼る。今見えているページの中央に、ページの半分まで（縦横比を保つ）で入る。
- 画像は線の下。選んだ画像は指で動かす・角をつかんで大きさを変える・長押しで削除・前面/背面。画像の操作は選んだ時だけで、ペンシルは線を描く。元に戻す・やり直すに入る。
- 画像のファイルは `Documents/notes/images/`（JSON には `imageKey` だけ）。長辺2048画素まで縮めて、写真は JPEG、透ける画像は PNG。ノートを消すと、そのノートの画像も消す。
- テスト用: 起動引数 `-UITestStubImage`（DEBUG のみ）で写真の選択を通さず、テスト用の画像（青地に赤）を貼る。

## 段2f: 読み込みと PDF への書き出し

- 一覧の「読み込む」（ファイルアプリ）で、今のアプリのノート（JSON）か PDF を1つ、画像を任意で選ぶ。JSON は新しいノートになる（id が重なれば新しい id）。PDF は、ページ数と大きさが合うノートになる（PDF は `Documents/notes/pdf/`）。
- 一覧の長押しメニュー「PDFで書き出す」: 線（PencilKit の描き方）・貼った画像・PDF の背景を重ねて書き出す。進み具合を出し、キャンセルできる。終わったら共有シート。
- テスト専用（DEBUG のみ）: 起動引数 `-UITestImportPaths <パス,…>` でファイル選択を飛ばして読む。

## 段2e: 編集画面の PDF の背景

- PDF から作ったノートを開くと、各ページの下に PDF のページを敷く（`PDFPageBackgrounds`）。対応表は `pdf/<id>.pages.json`。
- 見えているページ（上下1画面の余裕）だけを、ページの枠の幅×画面の倍率に合う細かさで、裏の直列キューで描く。拡大が止まると描き直すので、拡大してもくっきり出る。外れたページの画像は外す（描いた画像は 160MB まで覚えておく）。
- 1ページの画像は 1200 万ピクセルまで（A4 で 1点 4 ピクセル）。それより拡大すると少しぼやける（細かい所だけ描き分けるのは後の改善）。

## Apple らしい見た目（12/12）

本人の指示「なるべくデザインはアップルに寄せてほしい。元あるもののデザインを変更しても構わない」。Apple の Human Interface Guidelines（Toolbars、Adopting Liquid Glass）に合わせた。
- 編集画面: 別の道具の帯をやめ、道具をナビゲーションバーに入れた（`navigationItem.style = .editor`）。左に元に戻す・やり直す、真ん中に「ペン・消しゴム・投げ縄」「暗記マーカー」「定規」「画像」の塊。定規と画像は長押しで外せる（バーのカスタマイズ）。選んでいる道具は `isSelected`、ペンの記号はインクの色。背景や青の色付けはしない（iPadOS 26 では Liquid Glass になる）。
- 題名をタップすると「名前を変更」（UINavigationItemRenameDelegate）。ペンの色・太さのメニューに色見本と太さの記号。
- ページは枠線をやめて薄い影。「ページを追加」はシステムのボタン（iPadOS 26 はガラス）で真ん中に。ページはバーの下まで流れる。
- 一覧: 表をやめ、1ページ目の絵を並べる格子（フリーボード・メモのギャラリーと同じ）。大きな題名「ノート」、検索、新規は square.and.pencil、読み込みは square.and.arrow.down。長押しで名前の変更・PDFで書き出す・削除。ノートが無い時はシステムの「何もない」表示。

## 段2c: 暗記マーカー

- ツールバーの暗記マーカー（長押し・メニューで5色）でなぞると、その色の帯の付箋ができる（隠れた状態）。なぞりの点は帯の中心線、太さはページ幅×0.022（Dart と同じ）。線は描かない。
- 帯をタップするとその帯だけ見える（半透明・乗算）。もう一度で隠れる。ツールバーの目のボタンは、今見えているページの付箋を全部見せる／隠す（ページごと）。見せている状態はノートを開き直すと隠れた状態に戻る。
- 長押しメニューで色の変更・削除（元に戻す対応）。帯の保存は Dart の `stickers`（mask・mw）と同じキー。復習の記録・ラベル・ヒントは読んだ値を持って書き戻す。矩形の付箋は表示と保存だけ（作るのは帯だけ）。
- テスト用: `-UITestFingerInk` のとき指のなぞりも帯になる。UI テストの結果は `screenshots/marker-*.png`。

## 段2d: テキストボックス

- ツールバーの「テキスト」（Aa）を選んでページをタップ（指でもペンシルでも）すると、そこに箱ができてすぐ打てる。何も打たずに終えると箱は残らない。箱の上をタップすると打ち直す。打ち終えるのは、箱の外をタップ・道具を変える・元に戻す・画面を閉じた時。
- テキストの道具の長押しメニューで、次に作る箱の大きさ（小・中・大・特大）・色・太字・揃え・箱（なし・背景色・枠線）を選ぶ。箱を選んでいる時は、その箱にも当たる。
- ほかの道具のときは、箱をタップで選び、もう一度タップで打ち直す。選んだ箱は指でドラッグして動かし、右の辺のつまみで幅を変える（高さは文字に合わせて自動）。長押しで編集・大きさ・色・太字・揃え・箱・削除。どれも元に戻す・やり直すに対応。
- 保存は Dart の `textNotes` と同じキー（id・rect・text・color・fs・rot・b・i・u・st・ff・al・bs・bc・ed）。既定値の項目は書かない。知らない項目・回転・斜体・下線・取り消し線・フォント名は読んだ値をそのまま書き戻す（回転の操作はまだ無い）。
- PDF の書き出しと一覧のサムネイルにも描く（手書き・画像の上）。
- 新しいファイル: `Model/TextNote.swift`（形・見た目・位置の計算）、`Canvas/TextNoteDrawing.swift`（描き方）、`Canvas/TextNotesView.swift`（箱の層と入力欄）、`Tests/TextNoteTests.swift`。ファイルが増えたので `xcodegen generate` が要る。

## 段3-6a: 単語帳・クイズのカードの形（学びのたねと共有）

- カードと束の形を、今のアプリ（`lib/data/flashcards.dart`）と学びのたねの `decks.js`（`window.CARD_DECKS.push({...})`）の両方に合わせた。束は id・title・subject・style・parts、カードは id・no・page・part・section・kind・front・choices・answer・point・ja・etym・dueFrom。知らない項目は読んだまま書き戻す。
- カードの id は「束:部分:番号」のまま使う。覚え具合はこの id ごとに持つので、家のサーバーから入れても、学びのたねの decks.js から入れても同じカードになり、覚え具合が1つにまとまる。
- 覚え具合は今のアプリと同じ FSRS-5（同じ重み・同じ丸め）と同じ短いキー（st・df・ph・due・d・last・t・n・w）。家のサーバーの kv（`decks`・`deck:{束}:{部分}`・`cardProgress:{束}:{端末}`）の形で持ち、端末ごとに書いてカードごとに新しいほう（t）を使う。
- `CardStore`: 束の入れ替え、kv の取り込み（`applyKv`）と送る分（`pendingProgressKv`）、答えの記録、今日の復習・苦手・新しいカードの選び方（今のアプリの `select` と同じ）、端末の中への保存、学びのたねの decks.js の読み込み・書き出し。画面はまだ無い（次の段）。
- 学びのたね側の覚え具合の持ち方はまだ確かめていない（サイトの中身は暗号化されている）。カード id ごとの {"cards": {id: 覚え具合}} の形で渡せるようにしてある。
- 新しいファイル: `Cards/FSRS.swift`、`Cards/CardModels.swift`、`Cards/CardProgress.swift`、`Cards/ManabiDeckFormat.swift`、`Cards/CardStore.swift`、`Tests/CardTests.swift`。`xcodegen generate` が要る。

## 段3-6b: 単語帳の画面

- ノート一覧の左上（`rectangle.on.rectangle.angled`）から単語帳へ。設定アプリのような角丸のリストで、教科ごとに束を並べ、今日の復習・新しいカードの数を出す。
- 右上から学びのたねの `decks.js`（または束の JSON）を読み込む。1冊の画面の右上から、その束を学びのたねの `decks.js` の形で書き出せる（共有シート）。
- 1冊の画面: 覚えた・今日の復習・苦手の数、今日の復習・新しいカード・苦手・全部、部分（ページ・まとまり）ごと。
- めくる画面: 表を大きく、タップかスペースで答え（ポイント・訳・語源も）。4つの評価のボタンに次の間隔を出す。「もう一度」は全部めくってからやり直し。⌘Z で1つずつ取り消し（覚え具合も戻す）。キーボード: 1〜4、スペース、→ 正解、← もう一度、esc。終わると回数のまとめと、まちがえたカードだけもう一度。
- 単語帳は `Documents/cards` に保存（変わって少ししてから。裏へ回る前にも書き切る）。端末名は `swift-` で始まる名前を1度だけ作る。
- 新しいファイル: `Cards/StudySession.swift`、`Cards/CardLibrary.swift`、`Cards/DecksViewController.swift`、`Cards/DeckViewController.swift`、`Cards/StudyViewController.swift`、`Tests/StudySessionTests.swift`。`xcodegen generate` が要る。
- まだ: 家のサーバーとの同期（段3の同期でまとめて）、採点で×だった問題の取り込み。

## 段3-6c: 選択問題と、書いて答える

- 選択問題: 選択肢を角丸の行で出し、答えを見ると正解の行を緑の枠に、ほかを薄くする。正解の番号は「③ go」「3. go」や選択肢と同じ文字から読む（今のアプリと同じ）。
- 書いて答える: めくる画面の右上（`hand.draw`）でオン・オフ（覚えておく）。オンのとき下に PencilKit の書く枠（罫線・1つ戻す・消す）。「Apple Pencil だけで描画」の設定なら指では書かない。答えを見たとき、書いた文字を Vision で端末の中で読み（日本語・英語）、正解と合っていそうか・違うかもを枠の下に出す。照らし方は今のアプリの `judgeHandwrittenAnswer` と同じ（全角・①・記号のゆれ、括弧の補足、「／」で分けた候補、少しの読み違い）。
- 新しいファイル: `Cards/AnswerJudge.swift`、`Cards/AnswerPadView.swift`、`Tests/AnswerJudgeTests.swift`。`xcodegen generate` が要る。

## 段3-6d: 次のテストの範囲

- 1冊の画面のいちばん上に「次のテスト」。範囲（番号かページ、2つ目以降の範囲も）・テストの名前・テストの日を決められる。テストの日が過ぎると使わない。
- 行には日付・覚えた枚数・今めくる枚数。タップで、まだ答えていない・学び直し中・復習の時期のカードだけをめくる（全部終わっていれば範囲を全部）。今のアプリの `testRangeCards`・`unfinished`・`testRangeStats` と同じ。
- 家のサーバーの kv `testRanges`（`{束: {label, date, by, from, to, ranges, source, updated}}`）と同じ形で持ち、端末の中にも保存する。送る分は `pendingTestRangesKv()`（同期の段でつなぐ）。予定づくりもこの範囲を読む。
- 新しいファイル: `Cards/CardTestRange.swift`、`Cards/TestRangeViewController.swift`、`Tests/CardTestRangeTests.swift`。`xcodegen generate` が要る。

## 段3-6e: 続きから

- めくっている途中で閉じても、次に同じ範囲を開くと続きから（「続きから・1 / 20」）。まだめくっていないカードの順番と、やり直し待ちのまちがえたカードを覚える。7日より前の続きは使わない。範囲のカードが変わっていても残っているカードだけで続け、新しいカードは後ろに足す。
- 今のアプリと同じ kv `cardSession:{画面の名前}`（`{left, redo, missed, at}`、カードは「束|カードid」）。新しいほうを使い、終わったら時刻だけを送ってほかの端末でも消す。

## 段3-1a: ページ一覧
- 編集画面の右上「ページ一覧」（四角が4つのボタン）で、ページのサムネイルの格子をシートで出す。開くと今のページの所から始まる。タップでそのページへ移る。
- 長押しのメニュー: 前にページを追加・後ろにページを追加・複製・しおりを付ける/外す・削除（最後の1ページは消せない）。
- ドラッグで並べ替え。「選択」で複数のページを選んで、まとめて複製・削除。上の切り替えで「しおり」だけに絞れる。
- しおりは今のアプリと同じ `outline`（`[{id, page, title}]`）に読み書きする。題は「ページ N」。
- 複製は、線・画像・付箋・テキスト、まだ知らない項目の中まで id を新しくする（今のアプリの `_withNewIds` と同じ）。PDF から作ったノートでは、複製したページにも同じ PDF の背景を敷く（`pdf/<id>.pages.json` に書き足す）。
- ページの追加・複製・並べ替え・削除は、編集画面の「元に戻す」で戻せる。消したページの絵は取っておき、戻したら同じ絵を使うので、その前の線の元に戻す履歴もそのまま続く。
- スクロールしている間だけ、下に「3 / 12」を出す。
- 新しいファイル: `Model/PageOperations.swift`、`Editor/PageListViewController.swift`、テスト `Tests/PageOperationsTests.swift`、`UITests/PageListUITests.swift`（`xcodegen generate` が要る）。

## 段3-1b: ページの背景（プリントの写真・テンプレート）
- 今のアプリのノートのページの画像（`img`。プリントの写真など）を、編集画面・一覧の絵・PDF の書き出しに敷く。見えているページの分だけ裏で読む。
- 「ページを追加」の長押しで、新しいページのテンプレートを選ぶ: 白紙・横罫・縦罫・方眼・ドット方眼、紙の色（白・黄・黒）、線の間隔（5・8・12mm）。種類を選ぶとそのページを足す。前に選んだものを覚えて、次の「ページを追加」とページ一覧の「前に/後ろにページを追加」に使う。
- ページ一覧の長押し「テンプレートを変更」で、今あるページの背景を替える。元の画像は `originalImageKey` に残し、「元のページに戻す」で戻せる（PDF から作ったページも戻せる）。
- テンプレートは今のアプリと同じく PNG の画像として作り（同じ色・同じ線の間隔の計算）、`backgroundTemplate`・`backgroundSpacingMm` を書く。今のアプリでもそのまま開ける。
- 新しいファイル: `Model/PageTemplate.swift`、`Tests/PageTemplateTests.swift`（`xcodegen generate` が要る）。

## 段3-1c: ノート内検索

- 編集画面の右上の虫めがね（⌘F）で開く。iPad は吹き出し（出したままノートをスクロールできる）、iPhone は下からのシート。
- 印刷された文字・手書き・テキストボックス、今のアプリが保存した文字（`txt`・`handwrittenText`）をまとめて探す。全角・半角、大文字・小文字、空白の違いは見ない（今のアプリの `normalizeForSearch` と同じ）。
- 「すべてのページ / このページ」、件数と「前 / 次の一致」（⌘G・⇧⌘G）、ページごとの結果（前後の文と件数）。
- ページの文字は端末の中で読む（`Model/PageTextIndex.swift`）。PDF から作ったページは PDF の文字をそのまま使い、手書きだけ Vision で読む。写真のページは背景と手書きを1枚にして Vision で読む。読んだ分はノートを開いている間だけ覚える。
- 当たった所はページの上で黄色く光り、今見ている一致は橙色になる。
- 今のアプリが家のサーバーに置いた文字の配置（`tlk` の blob）を読む口（`PageTextLayout(blob:)`）はあるが、取ってくるのは同期の段で作る。
- テスト: `Tests/NoteSearchTests.swift`。

## 段3-6f: 苦手の記録・暗記・ノートの単語帳・書き出し

- 単語帳の一覧の右上（`chart.bar.xaxis`）で「苦手の記録」（今のアプリの弱点ダッシュボード）。単語帳のカード（「もう一度」2回以上でまだ定着していない）、ノートの暗記マーカーの付箋（`ng` が1回以上）、ノートの AI 問題（`aiQuizzes` の `ng` が1回以上）を集める。
  - 上に3つの数、教科別（Swift Charts の積み上げ棒と行）、最近2週間の暗記（ノートの `reviews` を日ごとに正解・まちがい）、苦手の多いもの（まちがえた割合＋最後にまちがえたかで並べる。15件、続きは「ほかの n 件」）、単語帳別、フォルダ別。
  - カードをタップすると、その束の苦手をめくる（タップしたカードから）。付箋はノートを開く（つなぎ口 `onOpenNote`。無ければその付箋だけ暗記）。
  - 右上の … から「苦手な付箋をめくる」（全部のノートの苦手な付箋を、苦手の順に暗記）と「苦手を書き出す」。
- 暗記（`StickerQuizViewController`、今のアプリの `quiz_screen.dart`）: 付箋の周りを切り抜いた絵を隠して出し、タップ・スペースで答え、4段階（1〜4）で答える。見せた付箋をもう一度タップすると×。終わると ○の数とまちがえたところ、「まちがえた付箋だけもう一度」「最初からもう一度」。答えは付箋の記録（`ok`・`ng`・`lw`・`at`・`due`・`fs`・`fd`・`cs`・`reps`・`lapses`、FSRS は今のアプリの `srs.dart` と同じ）と暗記の記録 `reviews`（`sid`・`pid`・`label`・`at`・`ok`・`g`）に書く（`NoteStickerReview`）。
- 暗記の途中経過（`QuizProgress`、今のアプリの `quiz_progress.dart`）: 周の並び・答え・×・位置・何周目かを24時間残す。家のサーバーの kv `quiz:<キー>` と同じ形（送る分は `QuizProgressStore.pendingKv()`、受け取りは `applyKv`。同期の段でつなぐ）。保存が無ければ、直近6時間の暗記の記録（30分以上あいた所より後）から続きを組み立てる。
- 苦手の書き出し（今のアプリの `exportWeakPoints` とその結果のシート）: まちがえた付箋のあるページの絵（隠す範囲に番号付きの赤い枠）と `prompt.txt` を一時フォルダに作り、プロンプトのコピー・共有シート（ファイルに保存・AirDrop）・Claude.ai を開く。単語帳の苦手なカードもプロンプトに入る。1冊の画面の書き出しメニューからは、その束の苦手なカードだけ。
- ノートの単語帳（`VocabularyViewController`、今のアプリの `vocabulary_screen.dart`）: 単語・読み・意味・例文と元のページ。＋で追加、タップで編集、スワイプ・長押しで削除（下の「元に戻す」・⌘Z）。… から「カードにしてめくる」（束 `vocab-<ノートid>`、カード id は `束:0:<単語id>` なので学びのたねにも書き出せる）。保存はノートの `vocabulary`（今のアプリと同じキー）。
- キーボードで答える（`TypedAnswerViewController`、今のアプリの `typed_answer_screen.dart`）: 題ごとの入力欄（自動修正なし）、英作文・和文英訳の語数、書きかけを `typedDraft:<id>` に残す、空欄の確認、提出。問題の中身と提出は呼ぶ側が渡す（「問題」の段でつなぐ）。
- 新しいファイル: `Cards/WeakPoints.swift`、`Cards/WeakPointCharts.swift`、`Cards/WeakPointDashboardViewController.swift`、`Cards/WeakPointExport.swift`、`Cards/QuizProgress.swift`、`Cards/StickerQuizViewController.swift`、`Cards/NoteVocabulary.swift`、`Cards/VocabularyViewController.swift`、`Cards/TypedAnswerViewController.swift`、`Tests/WeakPointTests.swift`、`Tests/QuizProgressTests.swift`。`xcodegen generate` が要る。
- まだ: 編集画面からの暗記・単語帳の入口（つなぎ方は下の通り、編集画面の担当がつなぐ）、AI 問題を解く画面、教科横断の「今日の復習」の暗記、家のサーバーとの同期。
