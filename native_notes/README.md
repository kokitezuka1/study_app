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

自宅サーバーのアドレス・合言葉・証明書をアプリに組み込むとき（端末ごとに入れなくてよくなる）は、
`xcodegen generate` の前に1回だけ（下の「自宅サーバーの組み込みの値」）:

```sh
python3 native_notes/scripts/make-home-defaults.py   # リポジトリのいちばん上で
```

## ファイルの役割

- `project.yml` … XcodeGen の設定（アプリ・単体テスト・UI テスト。iPhone と iPad）。`project-share.yml` は共有シートの拡張と App Group、`project-mac.yml` は Mac Catalyst を足す時だけ使う。
- `NotesApp/PrintNoteNotesApp.swift` … アプリの入口（SwiftUI の外枠）と、UIKit の一覧を載せる部分。
- `NotesApp/Model/InkModel.swift` … `Stroke` / `StudyPage` / `StudyDocument`。Dart 版（`models.dart`）と同じキー名・同じ形の JSON。
- `NotesApp/Model/NoteJSON.swift` … JSON の読み書き（日付は Dart の `toIso8601String` と合う形）。
- `NotesApp/Model/DocumentStore.swift` … `Documents/notes/<id>.json` の保存。変更から0.5秒後にまとめて書き、JSON を作って書くのは裏のキュー。
- `NotesApp/Canvas/InkBridge.swift` … `Stroke` と PencilKit の `PKStroke` / `PKDrawing` の相互変換。点ごとの太さ・濃さ・ペンの向きと傾き・時刻も移す（`docs/INK-FORMAT.md`）。キャンバスの書き出しは、前に読んだ線を覚えておき、変わった線だけを直す（`InkStrokeFingerprint`・`InkStrokeDiff`）。線の id は、同じ線（動かした・色を変えた線も）に前の id を引き継がせる。部分消しの線は残った範囲ごとに分ける。
- `NotesApp/Canvas/PageCanvasView.swift` … 1ページの枠。見えている間だけ `PKCanvasView`（`InkCanvasView`）を載せ、外れたら外す。元に戻す対象になったページは、元に戻す履歴が空になるまでキャンバスを捨てず、画面から下ろすだけにする（`isParked`）。部分消しの間の線の読み直しは、消し終わりにまとめる。手書きがぼやけないよう、キャンバスはページの画像座標を `inkScale` 倍した座標で描く（ページが画面に合うとき拡大率がほぼ1になる）。読み込むときに線へ拡大を掛け、保存するときに外して画像座標に戻す（線の id と「変わっていない」の判定はそのまま）。
- `NotesApp/Editor/NoteEditorViewController.swift` … 編集画面（ツールバー、ページの縦並び、拡大縮小、見えているページの管理、全ページで1つの元に戻す履歴、Pencil のダブルタップ・スクイーズ）。
- `NotesApp/EditorTools/` … エディタの道具（レーザーペン・図形の道具・あとで質問・囲んで選んでコピー＆貼り付け・2本指/3本指のタップ・1文字のショートカット・ページの回転・ナイト表示・線の種類・こすって消す・丸で囲んで選ぶ・Live Text・ペン先の位置・ツールバーのカスタマイズ・定規と三角定規と分度器・描いて止めて直した図形のつまみ）。下の「エディタの道具」。
- `NotesApp/Editor/ExtraUndoPatch.swift` … ページの操作を元に戻す・やり直す時、ノートの `extra` のうちその操作が変えたキーだけを戻す差分（後でほかの所が書いた会話・しおり・目次などは消さない。キーごと、中までは見ない）。テストは `Tests/ExtraUndoPatchTests.swift`。
- `NotesApp/List/NotesListViewController.swift` … ノートの一覧（新規・開く・名前の変更・削除）。
- `Tests/` … 単体テスト（JSON の形、保存の0.5秒、PencilKit との往復。点ごとの値と変わった線だけ直す書き出しは `Tests/InkFidelityTests.swift`）。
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
  - 消しゴムの跡（`mask`）: 部分消しの線は、残った範囲ごとに別の線にする。最初の1本は前の id、残りは新しい id（`docs/INK-FORMAT.md`）。
  - 線の id: 同じ線・投げ縄で動かした線・色を変えた線は前の id を引き継ぐ。同じ形の線を消して描き直すと id が変わる。
- 元に戻す／やり直しは PencilKit の履歴を全ページで1つ共有している。読み込みだけの操作は履歴に入らない。
- 画面の外にあるページのキャンバスは外している（描いた後に元に戻す対象になったページは、元に戻す履歴が空になるまで捨てずに画面から下ろす）。
- 拡大は外側のスクロールビューの transform ではなく、ページの枠を実際の大きさで並べ直し、各 `PKCanvasView` の `zoomScale` で描かせる（拡大中の一時的な見た目だけ transform）。拡大が止まったら確定する。シミュレーターでは3倍の拡大で線の太さと縁を確認したが、実機でも要確認。
- 今のアプリのノートを読み込むのは段2以降。今の形にないキー（`ink` など）は読んでも捨てる。

## 段2a: 投げ縄と定規

- 投げ縄（`PKLassoTool`）はツールバーの投げ縄ボタン。囲んだ線の移動・コピー・削除は PencilKit の標準の操作。
- 定規はツールバーの定規ボタンで入れ・切り（道具は変えない）。長押しで種類を選ぶ。「Apple の定規」の時だけ `PKCanvasView.isRulerActive`、ほかは `EditorTools/RulerOverlay.swift`（下の「ノートのタブ・定規」）。
- 投げ縄で動かした・色を変えた線は、PencilKit の点の並び（作った時刻・点）が同じなので前の id を引き継ぐ（同期で消して足したことにならない）。消して描き直した線は新しい id。囲んで動かす操作は XCUITest では作れないので、実機・シミュレーターで手作業で確かめる。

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
- 見えているページ（上下1画面の余裕）だけを、ページの枠の幅×画面の倍率に合う細かさで、裏の直列キューで描く。拡大が止まると描き直す。外れたページの画像は外す（描いた画像は 96MB まで覚えておく）。
- ページ全体の画像は 460 万ピクセルまで（A4 で 1点 3 ピクセル）。それより細かさが要る時（大きく拡大した時・大きな画面）は、見えている所（上下左右に 1/4 画面の余裕）だけを 512×512 ピクセルのタイルで重ねる（`PDF/PDFTiles.swift` の `PDFTileGeometry`・`PDFTileRenderer`、`PDF/PDFTileView.swift`）。最大の 5 倍でもくっきり出る。
  - 段は 2〜64 ピクセル/点。拡大の途中は前のタイルをそのまま拡大して見せ（新しくは描かない）、止まったら新しい段を描く。新しい段が見えている所にそろうまで前の段・下の画像を残すので、ちらつかない。
  - タイルは裏の2本の作業キューで描き、キューごとに別の PDFDocument を開く（同時に複数のスレッドで同じ PDFDocument を使わない）。見えなくなったタイルの頼みは捨てる。描いたタイルは 64MB まで覚えておく（複製したページとも使い回す）。メモリが足りない知らせで、覚えている画像とタイル・見えていないタイルを捨てる。
  - 描き方は `PDFPageImporter.draw`: 1枚のビットマップに `PDFPage.draw(with:to:)` で直接描く（回転・cropBox・元の PDF の注釈は PDFKit が合わせる）。前の「縮小画像を作ってから写す」（同じ大きさの画像が2枚要った）はやめた。
- 本棚の表紙・ページ一覧の絵（`List/ThumbnailCaches.swift`）: 描いた絵を Caches/Thumbnails/（notes・pages）に JPEG で置き、ページの中身の指紋（JSON の SHA-256）と背景の PDF の版で探す。開いた PDF と対応表はファイルが変わるまで使い回す。ページ一覧の指紋は裏のキューで作り、その間は前に出した絵をすぐ出す。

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
- `PageTextIndex` は検索・目次・ノートのAI が一緒に使う。どのスレッドから同時に頼んでもよい（覚えた配置は lock の中、読むのは裏の直列キュー1本）。頼みは足し合わせ、新しい頼みのページから読み、同じページは1度だけ読む。止めた回にも completion を1度だけ呼ぶ。検索を閉じても、止めるのは検索が頼んだ分だけ（`cancel(_:)`）。
- 当たった所はページの上で黄色く光り、今見ている一致は橙色になる。
- 今のアプリが家のサーバーに置いた文字の配置（`tlk` の blob）を読む口（`PageTextLayout(blob:)`）はあるが、取ってくるのは同期の段で作る。
- テスト: `Tests/NoteSearchTests.swift`、`Tests/PageTextIndexConcurrencyTests.swift`（同時に頼んでも失わない・1度だけ読む・止めた回も終わる）。

## 段3-2: ペンの設定と図形の認識
- ペンケース: ツールバーのペンは1〜8本（初めは黒・青のペンと黄色の蛍光ペン。前の「ペン1・ペン2」の設定は読み替える）。ペンのボタンの長押しで、よく使う4色・自分の色・「色を作る…」（`UIColorPickerViewController`。決めた色は「自分の色」に12色まで覚える）、よく使う3つの太さ、種類、「描いて止めると図形に直す」、蛍光ペンの「直線で引く」、「ペンの設定…」、ペンの追加・削除。
- ペンの種類は PencilKit のインク: ペン（`.pen`）・ボールペン／ラインペン（`.monoline`）・アートペン（`.fountainPen`）・鉛筆（`.pencil`）・蛍光ペン（`.marker`）。保存の線の `k` は今のアプリと同じ考え（鉛筆 `pencil`、アートペン `brush`、ボールペン `ball`、普通のペンは無し）。読み込むと同じインクで描く。
- 太さは今のアプリと同じ単位（0.2〜20、ページ幅 ÷ 500 が 1）で持ち、ページの幅に合わせて描く（写真の大きいページでも見た目の太さがそろう）。濃さ（10〜100%）はインクの色の透明度に掛ける（蛍光ペン以外）。
- ペンの設定の画面（設定アプリのような角丸のリスト。iPad はポップオーバー、狭い画面は下からのシート）: 書き味の見本、種類、色（パレット10色・自分の色・色を作る）、よく使う色と太さ（押すとその値、長押しで今の値に入れ替え）、太さ（平方根の目盛りのスライダー）、濃さ、補正、複製・標準に戻す・削除。
- 消しゴム: ボタンの長押しで種類（精密＝太さ一定のピクセル消し、標準＝ピクセル消し、ストローク＝線ごと。初めはストローク）、大きさ（小・中・大）、「自動で選択解除」（消し終えたら前のペンに戻る）、「ページを消去」（いま見ているページの手書きを全部消す。元に戻せる）。
- 図形の認識（`Pens/StrokeShapeRecognizer.swift`）: 今のアプリの `stroke_shape_recognizer.dart` をそのまま移した（直線・円弧・楕円・四角・傾いた四角・三角〜六角形）。足したもの: ほぼ丸い楕円は真円にする、軸と矢じりを一筆で描いた矢印。
- 描いて止める（`Pens/StrokeSnapper.swift`）: 線の終わりでペン先を0.35秒止めると図形を判定し、ページの上に輪郭を薄く出す（手ごたえあり）。そのまま離すと、PencilKit の線を図形の線に置き換える。止めたあと動かすと図形はやめる。置き換えは元に戻す1回分（戻すと手描きの線、もう一度戻すと消える）。蛍光ペンの「直線で引く」は止めなくても直線にする。
- 置き換えた図形は、輪郭の点の並びの普通の線として保存する（`shape` は書かない。今のアプリでもそのまま描ける）。今のアプリで作った図形の線（四角は2点など）は、輪郭の点の並びに直して描き、触らなければ図形のまま（`shape` と2点のまま）書き戻す。
- 書き出す時、形の変わらない線は前の線をそのまま使う（`k`・今のアプリの `ink` などの項目を落とさない）。
- まだ: 図形を出したまま動かして大きさ・向きを変える操作、投げ縄の設定（PencilKit の投げ縄には形・選ぶものの設定が無い）、消去フィルタ、筆圧の感度・先端・安定性の数値（PencilKit が決める）。
- 新しいファイル: `Pens/PenSettings.swift`・`Pens/PenStore.swift`・`Pens/PenToolbox.swift`・`Pens/PenSettingsViewController.swift`・`Pens/StrokeShapeRecognizer.swift`・`Pens/StrokeSnapper.swift`、テスト `Tests/StrokeShapeRecognizerTests.swift`・`Tests/PenSettingsStoreTests.swift`（`xcodegen generate` が要る）。
## 段3-1c: 目次（自動の章・しおり・ページへ移動）
- 今のアプリの目次（`toc_rules.dart`・`toc_service.dart`・`toc_panel.dart`・`go_to_page_dialog.dart`）と同じ規則。編集画面から出す角丸のリストに「目次」（章・節。節は字下げ、右に「p.3–5」の範囲）と「しおり」の2つのまとまり。いまの章は色と太字で示し、開くとそこへスクロールする。上の検索で章・しおりを絞る。
- タップでそのページへ。左へのスワイプで名前の変更・削除。長押しで「名前を変更・このページで章を分ける・下の章とまとめる・この章を消す」（しおりは名前の変更・削除）。下のツールバーに「元に戻す」と「Nページをしおりに登録」。左上のメニューに「ページへ移動…」（⌥⌘G）と「目次を作り直す」。章もしおりも無い時はシステムの「何もない」表示。並べ替えは無い（今のアプリと同じ。ページの並びで決まる）。
- 見出しの候補は今のアプリと同じ規則: 第N章/編/部/講/課/回・第N節、Chapter/Unit/Lesson/Part/Module/Week N、Section N、「1-2」「Ⅱ」「1.」「(1)」で始まる行、ページの上の方の大きい文字の行、ほかより大きいテキストボックスの1行。1ページ3つまで。毎ページ出るヘッダ・フッタは外す。
- 文字は、保存された `txt`・`hd`・`handwrittenText`・テキストボックスと、ノート内検索と同じ端末の中の読み取り（`PageTextIndex`）から使う。目次を開いた時にまだ読んでいないページを読み、読み終えたら増えたページの分だけ足す（作り直さない）。
- AI で章にまとめる口（`TocAsk`）は、AI の設定（家のサーバー）がある時に `TOC/TocAI.swift` の口を使う（今のアプリの `generateToc` と同じ JSON の形）。設定が無い時・AI が失敗した時は規則の見出しだけで作る（今のアプリと同じ）。
- 保存は今のアプリと同じ `toc`（`{id, title, lv, page, sum, src}`）と `tocMeta`（`basedOn`・`at`・`dismissed`）。本人が直した・足した章（`src: user`）は作り直しでも残り、消した章は作り直しでも戻らない。
- 新しいファイル: `TOC/TocModel.swift`（形・いまの章・範囲・直す操作）、`TOC/TocRules.swift`（見出しの規則）、`TOC/TocBuilder.swift`（作る・混ぜる・AI の依頼文と返事）、`TOC/TocPanelViewController.swift`（画面）、`TOC/TocController.swift`（編集画面とのつなぎ）、`TOC/GoToPagePrompt.swift`（ページへ移動）、`Tests/TocTests.swift`。`xcodegen generate` が要る。
## 段3: 履歴とロック

- 履歴（`History/`）: ノート全体を「バージョン」として `Documents/notes/history/<ノート>/<バージョン>.json`（本体。ノートの保存と同じ形）と `.meta.json`（軽い記録。今のアプリと同じキー id・at・label・pages・imgs）に残す。一覧は軽い記録だけを読む。
  - 決まりは今のアプリ（`lib/data/version_history.dart`）と同じ: 1冊に最大20件（古いものから消す）・開いて20秒後、書いていない時に1日1回の「自動保存」（書いている間は10秒ずつ、最大10回待つ）・「手動で保存」・復元の前に今の状態を「復元前」として残す。
  - 復元はノートの中身（題名・ページ・知らない項目）を入れ替え、id・作った日・グループ・同期の設定は今のまま。保存する前に、ディスクのノートから「モデルに無い項目」を付け直す（`ExtraCarry`）。
  - 画面: 角丸のリスト（日時・種類・ページ数・1ページ目の絵）、左へスワイプで削除、右上で今の状態を保存。行をタップでページを縦に並べて見る画面、右上「復元」で確かめてから戻す。
- ロック（`Lock/`）: 今のアプリのノートごとのパスコードの代わりに、Face ID / Touch ID / 端末のパスコード（`LAContext` の `.deviceOwnerAuthentication`）。どのノートにかけたかは UserDefaults の `noteLocks`（今のアプリと同じ名前）に、この端末だけ。
  - 決まりは今のアプリと同じ: アプリを起動するたびに、最初に開く時だけ求める（解除したら終えるまで開いたまま）。かけた直後は開いたまま。かける・外すときも持ち主か確かめる。端末にパスコードが無ければ使えない。
  - 一覧から開く時は `NoteLockFlow.openIfAllowed`、編集画面の「…」に `NoteLockFlow.menuAction`。開いたまま再ロックした時の画面は `NoteLockViewController`。
- Info.plist に `NSFaceIDUsageDescription` が要る。
- 新しいファイル: `History/NoteHistoryStore.swift`、`History/NoteHistory.swift`、`History/NoteVersionRenderer.swift`、`History/NoteHistoryViewController.swift`、`History/NoteVersionPreviewViewController.swift`、`Lock/NoteLock.swift`、`Lock/NoteLockViewController.swift`、テスト `Tests/NoteHistoryTests.swift`・`Tests/NoteLockTests.swift`（`xcodegen generate` が要る）。
## 段3-2: フォルダと本棚

今のアプリの `library_screen.dart`・`library_provider.dart`・`folder_store.dart` を移した。見た目はファイル・メモ・フリーボードに寄せた。
- 外枠（`Library/LibrarySplitViewController.swift`）: 左にサイドバー（サイドバーの見た目のリスト）、右にノートの格子。サイドバーは「すべて・お気に入り・未分類・ゴミ箱」（数つき）、「単語帳」、「フォルダ」（中のフォルダは開いたり閉じたり）。右上のボタンで新しいフォルダ。狭い画面（Slide Over）では、サイドバーの一覧から押して入る。ノートを開いている間はサイドバーを隠し、左の端からのなぞりでも出さない（ペンの線を取られないため）。
- 一覧（`List/NotesListViewController.swift`）: 上にフォルダのタイル（色・冊数・中のフォルダの数・お気に入りの星）、下にノートの絵。フォルダを押すと中へ。戻るボタンが道筋になり、フォルダの中では題名を押すと上のフォルダへのメニューと、名前の変更・お気に入り・新しいフォルダ・移動・削除が出る（ファイルアプリと同じ）。
- 新規ノートは今いるフォルダに入る（題は今のアプリと同じ「ノート 月/日」、同じ名前があれば「(2)」）。新規ボタンの長押しで新しいフォルダ。読み込んだノートも今いるフォルダへ。⌘N・⇧⌘N。
- 「…」のメニュー: 選択・新しいフォルダ・並べ替え（更新日・作成日・名前の順と逆。今のアプリと同じ名前 `librarySort` で覚える）・教科ごとに分ける（教科ごとの見出し、教科なしは最後）。
- 検索: 題名とフォルダ名。今の場所の中（フォルダなら下のフォルダも）を探す。
- ノートの長押し: 開く・名前と教科を変更・お気に入り・複製（画像・PDF の背景も新しいキーでコピー、「◯◯のコピー」）・フォルダに移動（ファイルアプリのような移動先のシート、「新しいフォルダを作って移動」も）・PDFで書き出す・ゴミ箱に入れる。
- フォルダの長押し: 開く・お気に入り・この中に新しいフォルダ・名前を変更・色（9色、今のアプリと同じ値）・移動・削除（中身は一つ上へ出す。同じ名前があれば「名前 2」）。サイドバーの行は左へなぞって削除・名前の変更。
- ドラッグ: ノートやフォルダを、格子のフォルダ・サイドバーのフォルダ／未分類（フォルダから出す）／ゴミ箱／お気に入り／すべて（フォルダをいちばん上へ）に落とす。ドラッグ中にほかのノートを押すと一緒に運べる。
- 選択: ノートとフォルダを選んで（「…」の「選択」か、2本指でなぞる）、まとめて移動・お気に入り・複製・PDFで書き出す（1つの共有シートで全部）・削除（ノートはゴミ箱、フォルダは中身を一つ上へ出す。フォルダがある時は確かめる）。選んだフォルダの中のものは親と一緒に動く。移動・削除・お気に入りは「元に戻す」1回で戻る。ゴミ箱では元に戻す・完全に削除。
- 新しいノートの用紙: 新規ボタンは覚えた用紙（白紙・横罫・縦罫・方眼・ドット方眼、紙の色、線の間隔。編集画面の「ページを追加」と同じテンプレート）で作る。長押しの「用紙を選んで新規ノート…」で絵を見て選ぶ（選んだ用紙を次からも使う。`notes.newNotePaper.v1`、「ページを追加」の用紙とは別に覚える）。
- この端末だけに保存: ノートの長押しで切り替え（今のアプリと同じ `sync: false`、更新日時も今にする）。オフにする時は確かめ、家のサーバーとほかの端末から消す（この端末には残る。画像はサーバーに残す）。同期の仕組みは `sync: false` のノートを送らず・受け取らず・画像も取りに行かず、消した時もサーバーに知らせない。一覧の絵の左上に雲に斜線の印。
- ゴミ箱: 削除したノートは `trashed`（時刻）を付けてゴミ箱へ。30日たつと自動で完全に消す。押すと「元に戻す・完全に削除」、右上で「空にする」。
- 元に戻す: フォルダの作成・名前・移動・削除・色・お気に入り、ノートの移動・お気に入り・ゴミ箱は、左上の「元に戻す」（長押しでやり直す）・本体を振る・⌘Z で戻せる。完全に削除したときは履歴を捨てる。
- 保存の形（今のアプリと同じ）: ノートのフォルダはノートの `group`（「英語/単語」の道筋）、お気に入りは `favorite: true`、ゴミ箱は `trashed`。どれもノートの JSON のいちばん上の項目だけを書き換え、ほかの項目はそのまま、更新日時は動かさない。ノートの無いフォルダ・色・お気に入りのフォルダは `notes/library/folders.json` に `{folders: {道筋: 色}, favorites: [...], edited: ミリ秒}`（家のサーバーの kv `library:folders` の値と同じ中身。`FolderStore.applyRemote` で新しいほうを取る。同期は `FolderSyncBridge`）。
- 新しいファイル: `Library/FolderTree.swift`（道筋・フォルダの計算・並び順・場所）、`Library/FolderStore.swift`、`Library/LibraryFileEditor.swift`、`Library/LibraryController.swift`、`Library/LibraryActions.swift`（メニュー・確認・移動先のシート）、`Library/LibraryDragDrop.swift`、`Library/LibrarySidebarViewController.swift`、`Library/LibrarySplitViewController.swift`、テスト `Tests/LibraryTests.swift`（`xcodegen generate` が要る）。
- 追加のファイル: `Library/LibrarySelection.swift`（選んだものの整え方・まとめての移動と削除・新しいノートの用紙・この端末だけ）、`Library/NewNotePaperViewController.swift`（用紙を選ぶシート）、テスト `Tests/LibrarySelectionTests.swift`（`xcodegen generate` が要る）。
- フォルダの「…」に「このフォルダのAI問題」（今のアプリの `_generateGroupQuiz`）。下のフォルダも含めたノートのページから8問の4択を作って保存し、4択かフラッシュカードで解く（`AIStudy/GroupQuiz.swift`・`GroupQuizViewController.swift`）。
- まだ: ノートのタブ。
## 段3-7: 家のサーバーとの同期

- ノート・ページ・画像（`img`・`originalImageKey`・`imageNotes`）・文字の配置（`txl-<画像のキー>`）・kv を、今のアプリと同じ家のサーバー（PocketBase の `notes`・`pages`・`blobs`・`kv`）と送り合う。行の id・ヘッダー `X-Printnote-Key`・行の形（`meta`・`data` と `crdt: 1` の印、`edited`・`deleted`・`device`）は `home_sync_api.dart` と同じなので、今のアプリと同じノートを読み書きできる。
- 版は今のアプリと同じ HLC（`<13桁のミリ秒>-<4桁>-<端末>`）。部品（線・画像・付箋など）ごとに新しい版を残し、消したものは墓石で伝える（`hlc.dart`・`doc_crdt.dart` の移植。同じ規則・同じ JSON）。このアプリの画面は版を付けずに保存するので、送る前に「最後に版を付けた内容」との差から版を付ける。取り込んだ直後に古い内容のまま保存されても、取り込んだ分は消さない。
- 受信は `(updated, id)` の続きから取り、失敗したら少しずつ間を空けて（送信 15 秒→最大 5 分、受信 30 秒→最大 10 分）やり直す。送り待ち・続きの位置などは `Application Support/home-sync/` に覚える。
- 単語帳の kv（`cardProgress:*`・`testRanges`・`cardSession:*`）は `CardSyncBridge` が集めて送り、`decks`・`deck:*` などを受け取って `CardStore.applyKv` に渡す。
- 設定画面（`HomeSyncSettingsViewController`）: サーバーのアドレス（予備も1つ）、合言葉（キーチェーンに置く）、ルート証明書（任意）、同期のオン/オフ、接続テスト、最後に同期した時刻・送り待ちの数・エラー、「今すぐ同期」、画像を前もって取るか（Wi-Fi のとき など）。アドレスと合言葉は何も組み込んでいない。本人が入れる。
- 小さなデータ（kv）の受け口（`Sync/StudyKvSyncBridges.swift`・`Sync/AgendaSyncBridge.swift`）: 授業でわからなかったこと `classQuestion:{id}`、暗記の途中経過 `quiz:{キー}`、フォルダ `library:folders`、予定まわり（`agenda:`・`agendaChecks:`・`diaryStatus`・`brief:`・`briefChange:`・`studyGoals`・`goalCoach`・`sapuri:schedule`・`sapuri:selfReport`。届いたものは `AgendaHub.receiveKV`、合わせた値を返されたら送り返す）。予定の側の `AgendaRemote` は `HomeSyncAgendaRemote`（kv は同期の表、問題は `assignments`、予定づくりは AI 中継の `/ai/agenda`）。どれも今のアプリと同じく、つないだ後にこの端末で変えた分だけを送る。受け口を増やしたので、kv の受信の位置を1回だけ最初に戻す（`kvHandlersVersion`）。
- 録音（`Sync/RecordingSyncBridge.swift`、`recording_sync.dart` と同じ）: 情報は kv `recording:{id}`、文字起こし・要約は kv `recordingInsight:{id}`、音声は blob `recordings/{ファイル名}`。音声を置いてから情報を書く。送るのも取るのもファイルのまま（`uploadBlobFile`・`downloadBlobFile`、URLSession の upload(fromFile:)・download）。他の端末の音声は再生・文字起こしのときに取る（`RecordingStore.fetchRemoteFile`）。前からあった録音もつないだ後に1回送る。
- ノートの PDF 背景（`Sync/PDFBackgroundSyncBridge.swift`、このアプリだけ。今のアプリは PDF を画像にするので相当するものが無い）: PDF は blob `pdf/<ノートid>.pdf`（1回だけ置く）、対応表は kv `pdfPages:<ノートid>` = `{pages: {ページid: 番号}, pdf: キー}`。受け取った側は対応表をすぐ書き、PDF はノートを開いたとき・前もって取る条件のときに取って、開いている編集画面が背景を読み直す。
- まだ無いもの: 裏での（アプリを閉じている間の）ダウンロード、AI の設定の受け取り（今のアプリは組み込みで、同期では送らない）。`lookupWord:`・`cardTime:` の kv は `Sync/StudyLogSyncBridge.swift` で送る（下の「覚える・解くの残り」）。グループの4択（`groupQuiz:{id}`）は `Sync/GroupQuizSyncBridge.swift` でつないだ（kv の受け取り口の版を "3" にした）。
- 新しいファイル: `Sync/` の `HLC.swift`・`DocCRDT.swift`・`SyncJSON.swift`・`HomeSyncAPI.swift`・`HomeSyncTransport.swift`・`HomeSyncStorage.swift`・`HomeSyncEngine.swift`・`HomeSyncConfig.swift`・`CardSyncBridge.swift`・`StudyKvSyncBridges.swift`・`AgendaSyncBridge.swift`・`RecordingSyncBridge.swift`・`PDFBackgroundSyncBridge.swift`・`HomeSyncController.swift`・`HomeSyncSettingsViewController.swift`、テスト `Tests/HomeSyncHLCTests.swift`・`Tests/DocCRDTTests.swift`・`Tests/HomeSyncEngineTests.swift`・`Tests/HomeSyncAPITests.swift`・`Tests/HomeSyncBridgeTests.swift`（`xcodegen generate` が要る）。つなぎ方（`PrintNoteNotesApp`・編集画面・一覧）はまだ入れていない。
## 段3-7: 録音

- 編集画面のツールバーに2つのボタン（`Recording/RecordingToolbarItems.swift`）。マイクで録音を始め、録音中は赤い停止ボタンと経過時間（このノートの録音のとき）。波形で録音の一覧を吹き出しで出す（iPhone は下からのシート）。
- 録音はアプリ全体で1つ。別のノートを開いても、裏に回っても続く。今のアプリと同じ AAC・22.05kHz・モノラル・64kbps の m4a。電話などで止まったら一時停止にし、終われば続ける（システムが続けてよいと言った時）。自分で一時停止・再開もできる（止まっていた時間は長さに入れない）。
- 一覧（`RecordingsViewController`）: ボイスメモのように下に大きな赤いボタンと、録音中は経過時間・音の大きさの波形・一時停止。行を押すと再生して行が広がり、位置のスライダー・15秒戻る/進む・録音したページを開く・書き出す・削除。左へスワイプで削除・名前の変更、長押しのメニューも同じ。
- 詳しい画面（`RecordingDetailViewController`）: スライダー・15秒戻る/進む・速さ（0.75〜2倍）、「要約」「文字起こし」。文字起こしの行を押すとその時刻から再生し、再生中の行に色が付いて流れる。コピー・ノートに加える（編集画面が口をつないだ時）・名前の変更・書き出す・削除。
- 文字起こしは端末の中（`SFSpeechRecognizer`、日本語、句読点つき）。録音を止めると自動で始める（今のアプリと同じ設定キー `recordingAutoInsights`、既定はオン）。文の区切りと時刻の割り振りは今のアプリの `splitIntoSentences` と同じ。iOS 26 の SpeechAnalyzer の方式はまだ移していない。
- 要約（家のサーバーの Claude）は作らない。同期で届いた要約は見せる。
- 保存は今のアプリと同じ形: 音声は `Documents/recordings/<ノートの id>_<ミリ秒>.m4a`、一覧は `recordings/note_recordings.json`（Hive の箱 `note_recordings` と同じ `{ノート: [{id, doc, file, at, ms, page, title}]}`）、文字起こしは `recordings/recording_insights.json`（`{録音: {segments: [{s, e, t}], summary, transcribedAt, summarizedAt}}`）。知らない項目は読んだまま書き戻す。
- 名前の変更は `title` に書く（今のアプリでは Podcast の名前に使うキー。今のアプリで開くと「Podcast」と出る）。
- 同期の口: `RecordingStore` の `onSaved`・`onUpdated`・`onDeleted`・`fetchRemote`・`onInsightStored`・`onInsightDeleted`・`putRemote`・`removeRemote`・`putRemoteInsight`（家のサーバーの kv `recording:{id}`・`recordingInsight:{id}`、blob `recordings/<ファイル名>`）。つなぐのは同期の段。
- Info.plist に要るもの: `NSMicrophoneUsageDescription`、`NSSpeechRecognitionUsageDescription`、`UIBackgroundModes` に `audio`。
- 新しいファイル: `Recording/` の `NoteRecording.swift`・`RecordingInsight.swift`・`RecordingTiming.swift`・`RecordingStore.swift`・`NoteRecorder.swift`・`RecordingPlayer.swift`・`RecordingTranscriber.swift`・`RecordingInsights.swift`・`RecordingActions.swift`・`RecordingControlPanel.swift`・`RecordingCell.swift`・`RecordingsViewController.swift`・`RecordingDetailViewController.swift`・`RecordingToolbarItems.swift`、テスト `Tests/RecordingTests.swift`（`xcodegen generate` が要る）。
## 段3-AI: ノートへの質問・AIで書き換え・翻訳・手書き認識

- 今のアプリと同じく、Claude の API は直接呼ばない。自宅サーバーの AI 中継 `POST /ai/generate` に、依頼文とページの絵（長辺1568px の JPEG を base64）を送る。合言葉は `Authorization: Bearer`。チャットと編集は `stream: true` で、Server-Sent Events（`delta`・`done`・`error`）を読みながら答えを出す。サーバーが会話を覚えていない（409）ときは、画像と履歴をつけて送り直す。
- サーバーの URL（予備の URL も）・合言葉・ルート証明書（PEM）は、本人が設定で入れる（`NoteAI.makeSettings()`）。既定は空。合言葉はキーチェーン、URL と証明書は UserDefaults（`notes.ai.*`）。最後につながった URL を先に試す。
- 「ノートに質問」: メッセージアプリのような吹き出しのチャット。答えは根拠のページ番号つき。履歴は今のアプリと同じノートの `chat`（`[{role, text, created}]`）に保存する。上の切り替えで「質問」「編集」。質問のつもりで編集を頼むと（AI が `[[EDIT]]` と返す）、そのまま編集として続ける。
- 「編集」と「AIで書き換え」: ページの文字（ノート内検索と同じ読み取り。L番号）・テキストボックス（T）・付箋（S）を渡し、今のアプリと同じ依頼文で変更案（`ops`）を受け取る。文字の書き足し・書き換え・削除、暗記マーカー・付箋、アウトライン、ページの追加・挿入（テンプレートも）・削除・移動・複製、ノート名の変更、カード・問題の追加。案は一覧でチェックし、「下見」で前後の差分（消える所は赤の取り消し線、増える所は緑）を見てから入れる。入れた変更は編集画面の「元に戻す」1回でまとめて戻せる。
- 文字のページは、今のアプリのように文字を画像にせず、白紙に題（太字）と本文のテキストボックスを置く。
- カード・問題は単語帳・課題の側へ渡す（`NoteAIHost.aiAddCards`・`aiAddProblems`。つなぐまでは「まだつながっていません」と出す）。
- 「翻訳」: 選んだ文章、またはページ（絵と端末で読んだ文字）を日本語・英語へ。日本語が多ければ英語へ訳す。
- 「文字に変換」: 選んだ手書きを Vision（日本語・英語）で読み、線のあった所にテキストボックスとして置く。文字の大きさは行の数から決める（今のアプリの convertSelectionToText と同じ）。元に戻せる。
- 返事の速さ（設定「AI」→「返事の速さ」。`AI/AIAnswerPreferences.swift`。既定は「速さを優先」）: 速さを優先では、9ページ以上のノートの最初の質問で見ているページのまわり8ページだけを送る（`NoteAIChatService.plan`。依頼文は「ページ5〜12の写真」のように本当のページ番号で言う）。「全体・まとめ・すべて」などの言葉や、範囲の外のページ番号（「18ページ」「p.18」）を書いた質問では範囲を広げて送り直す。続きの質問は絵を送らない。チャットを開いたらすぐ、送るページの絵を裏で描いておく（`prewarmPages`）。待つ間は「ページ3〜10を読み込んでいます…」→「考えています…」と出し、最初の文字が届いたら答えを書きながら見せる。囲んで質問は速さを優先のとき軽いモデル（`model: haiku`）で答える。「丁寧さを優先」は今までどおり全体（30ページまで）といつものモデル。
- 横の枠「学習アシスタント」（`NoteAI.makeSidebar`）: チャットと、ほかの AI の画面（4択・記述・学習ガイドなど）をタブで並べる。
- 編集画面とのつなぎ: 編集画面を `NoteAIHost` にして、`NoteAI.makeChat`・`makeRewrite`・`makePageTranslation`・`makeTranslation`・`convertHandwriting` を呼ぶ。`AIClient` は単語帳・クイズの AI と共有する。
- 新しいファイル: `AI/AIClient.swift`、`AI/NoteAIChat.swift`、`AI/NoteAIEditor.swift`、`AI/HandwritingRecognition.swift`、`AI/AIFormatting.swift`、`AI/NoteAI.swift`、`AI/AIChatViewController.swift`、`AI/AIEditPreviewViewController.swift`、`AI/AITranslationViewController.swift`、`AI/AISettingsViewController.swift`、`AI/AISidebarViewController.swift`、テスト `Tests/NoteAITests.swift`（通信は偽物に差し替え、ネットにはつながない）。`xcodegen generate` が要る。
## 段3-AI: AIで学ぶ（4択・フラッシュカード・記述の添削・カードづくり・暗記マーカーの候補）

- 今のアプリの `claude_service.dart`（問題づくり・採点）、`ai_quiz_screen` / `ai_flashcard_screen` / `ai_written_screen`、`marker_suggestion_service.dart`、`class_questions.dart` を移した。置き場は `NotesApp/AIStudy/`。
- AI の呼び方は `AIStudyTransport`（`/ai/generate` と `/ai/marker-suggestions` と同じ中身: prompt・images（長辺1568px の JPEG）・json・schema・model（sonnet / haiku）・timeout）。コーディネーターがほかの AI の口につなぐ。同じ形で家のサーバーへ送る `HomeServerAIStudyTransport` もある（送り方は `AIClient.send` と同じ。AI の設定・つなぐ先・組み込みの値を使い、ルート証明書と2つのアドレスも同じ）。
- 依頼文と答えの読み取りは `AIStudyPrompts`（今のアプリと同じ文・同じ JSON の形。前後の文やコードブロックは無視して `{…}` を読む）。
- 4択: 苦手な付箋（`ng` が1以上）のページの絵と、前に作って間違えたAI問題（10問まで）から5問。これまでの正答率で難しさを変える（80%以上で難しく、40%以下で易しく。5問未満は変えない）。解くときは4択（正解が緑・選んだ誤りが赤・解説）かフラッシュカード（タップで裏返し・できた／まちがえた）。横にめくる。結果の画面で間違えた問題だけやり直せる。
- 記述: このページだけ／ノート全体から5問（模範解答・採点の要点つき）。添削は文字だけで AI に頼み、70点以上を正解にする。
- 記録はノートの JSON の `aiQuizzes`・`aiWritten`（今のアプリと同じキー: q・choices・ci・exp・ok・ng・lw・at／q・ma・rub・ua・sc・fb）。今の `StudyDocument` には項目が無いので `extra` の中を読み書きする。知らない項目は残す。
- カード: ページの絵から単語帳のカード（front・back・point・kind・choices）を作り、選んで「(ノート名)のカード」（束 `chat-ノートid`・部分 `main`・カード id `束:番号`）に入れる。今のアプリのノートの AI が入れる束と同じ形なので、単語帳・学びのたね・家のサーバーで同じカード・同じ覚え具合になる。作った4択問題もカード（choice）にできる。同じ表のカードは入れない。取り消せる。
- 暗記マーカーの候補: ページの絵・読み取った文字の行・今ある付箋の枠を送り、AI は「どの行のどの文字列か」を返す。枠は端末で読んだ文字の位置から求め、文字の高さ×0.12 だけ広げる（行が見つからなければ AI の枠）。今ある付箋や先の候補と半分より多く重なるものは捨てる。採用すると、その枠を覆う横一本の帯（太さは枠の高さ）。表示は `MarkerSuggestionOverlayView`（点線の枠と ✓ ✕）と `MarkerSuggestionBar`（候補の数・すべて採用）。
- 授業でわからなかったこと: 記録のシートと置き場（kv `classQuestion:{id}` と同じ形、新しいほうを使う）。同期は `ClassQuestionSyncBridge` がつなぐ（送り待ちはアプリを閉じても残る `classQuestionsUnsent`）。
- 新しいファイル: `AIStudy/*.swift`、`Tests/AIStudyTests.swift`。`xcodegen generate` が要る。
- グループ（フォルダ）をまたぐ4択と学習ガイドの作成は移した（下の「前のアプリとの差を埋めた分」）。
- まだ: 翻訳・質問チャット（ai-chat の担当）。
## 段4-1: 予定・問題・受講予定表・目標の日・朝のまとめ

- 学習マネージャーの「今日の予定」を、リマインダーのような一覧で出す（`AgendaViewController`）。上に「今日 / 明日」。朝のまとめ・いまやること・進み具合（輪）・時間帯ごとのまとまり・日記から・近い提出とテスト・今週の受講（スタサプ）。
- 丸のタップか右スワイプで完了、左スワイプで削除（数秒「取り消す」が出る）。長押しのメニュー・詳細シート。項目からカード（範囲のカードをめくる。全部済んだら完了）・問題・ノートを開ける。
- 「作り直す」は要望欄つき（閉じても下書きを残す）。家のサーバーで作るので、つながっていないときは理由を出す。
- 右上のメニューから「問題」（やること・採点待ち・採点済み）、「受講予定表」（1週ずつ。講義ごとに自己申告の丸）、「目標の日」（追加・編集・ピン・削除と取り消し、家庭教師のメモ）。
- データは今のアプリと同じ kv のキーと形: `agenda:{日付}`、`agendaChecks:`・`agendaUnchecks:`・`agendaHidden:`・`agendaUnhidden:{日付}`（新しい時刻のほうが勝つ）、`diaryStatus`、`assignmentsCache`、`sapuri:schedule`、`sapuri:selfReport`、`studyGoals`、`goalCoach`、`brief:{日付}`、`briefChange:{日付}`、`briefChangeDismissed:{日付}`、`reviewDone`。端末の中は `Documents/agenda/kv.json` に保存する。
- 家のサーバーとのやりとりは `AgendaRemote`（初めは `OfflineAgendaRemote`）。同期は `AgendaSyncBridge` が `AgendaHub.connect(remote:)` と `AgendaHub.receiveKV(key:value:)` をつなぐ。端末のカレンダーは使わない（今のアプリも使っていない）ので、Info.plist に足すキーはない。
- 入口は `AgendaHub.makeDefault(documents:cards:)` で作り、`hub.makeRootViewController(showsDoneButton: true)` を出す。
- まだ無いもの: 問題の PDF の取り込み・提出・答えの書き足し、ウィジェット。
- 予定の通知（`Agenda/AgendaNotifications.swift`）: 今のアプリと同じ決まり（`ReminderSchedule.agendaPlans`。今日・明日・あさっての、これから始まる時間帯ごとに「N分前」、時刻の無い最優先は 20:00 に1回、済んだ・削除した項目は出さない）。`AgendaHub` が `AgendaNotificationSource` になり、`AgendaNotificationBridge` が予定が変わるたび（`agendaDataChanged`、0.3秒まとめる）と前面に戻ったときに予約し直す。iOS は通知を64件までしか覚えないので、予定の通知は早い順に 64 件（毎日の復習がオンなら 63 件）まで。起動して最初の1回は必ず予約し直す（前の起動の古い通知を消す）。設定は今までどおり `notification_settings`（agenda・agendaLead・agendaAsked）。
  - 許可は、予定の画面を初めて開いたときに一度だけ「予定を通知しますか？」と聞き、「通知する」を選んだときに求める（今のアプリの `_askNotifyOnce`）。右上のベルで「時間ちょうど・5分前・10分前・通知しない」。オンのとき「進み具合」の下に「次の通知 12/13 07:00 ・ …」。
  - 通知を押すと、その日（今日・明日）の予定をその時間帯まで送って開く（目印 `agenda:日付:時間帯ID`）。起動直後は画面ができるまで待つ。
  - 今のアプリと同じく、通知するのは予定の時間帯だけ（問題の締切そのものは通知しない。予定に入った問題は時間帯の通知に入る）。
- 授業の振り返り（今のアプリの `class_questions.dart`・`_questionsCard`・`_toggleItem`）: 予定の画面に「授業でわからなかったこと」（まだ解決していないもの・「記録する」・「わかった」のボタンと左スワイプ・タップでノートのそのページを開く）。記録の形は kv `classQuestion:{id}`（id・text・subject・date・note_id・page・resolved・at）、置き場は AIStudy の `ClassQuestionStore.shared`（ノートの AI の画面と同じもの）。家のサーバーの予定づくりがこれを振り返りの項目（`class_question`）にし、その項目を完了にすると「わかった」に、外すと未解決に戻す（`AgendaHub.toggleItem`）。振り返りの項目の「振り返る」で、記録したノートのそのページを開く。今のアプリにも時間割は無く、授業が終わった時に自分から聞く仕組みは無い（同じにした）。`classQuestion:*` の同期はまだつないでいない（送る分は `ClassQuestionStore.pendingKv()`）。
- テスト: `Tests/AgendaNotifyTests.swift`（上限・押したときの行き先・学習マネージャーからの予定・振り返りの解決・記録の形）。`xcodegen generate` が要る。
- 新しいファイル: `Agenda/` の下（`AgendaSupport`・`AgendaModels`・`AgendaService`・`Assignments`・`Sapuri`・`StudyGoals`・`Brief`・`AgendaHub`・`AgendaCells`・`AgendaViewController`・`AssignmentsViewController`・`SapuriViewController`・`GoalsViewController`）、`Tests/AgendaTests.swift`。`xcodegen generate` が要る。
## アプリ全体の検索
- 今のアプリの「ノートを検索」（`search_screen.dart`）を移した。ノートの題名・教科・フォルダ・しおりの題、ページの文字（今のアプリが読み取った `txt`・手書きの `handwrittenText`・テキストボックス、この端末で読み取った文字）、単語帳のカード（表・答え・ポイント・訳・選択肢）をまとめて探す。ごみ箱（`trashed`）のノートは探さない。
- 文字のそろえ方はノート内検索と同じ（全角・半角、大文字・小文字、空白の違いを見ない）。
- 並べ方: ノートごとのまとまりで、ノートの行（題名・教科）→ 一致したしおり → 一致したページ（ページ順）。ページは3つまで出し「ほかに N 件を表示」で全部。ノートの順は、題名が検索語で始まる → 題名に含む → 教科・フォルダ・しおり → 本文だけ、同じ段の中は新しく更新された順（今のアプリの一覧の順）。カードは表が同じ → 表が検索語で始まる → 表に含む → 答えなどに含む。
- 切り出しは今のアプリと同じ「当たった所の前20字・後ろ40字、空白は1つに」。当たった語は太字。
- 画面は Apple の検索と同じ形: UISearchController（スコープ「すべて・題名・本文・単語帳」）、何も打っていない時は「最近の検索」（10件、スワイプで削除・消去）、見つからない時はシステムの表示。下の帯（メールアプリと同じ）に件数。
- 索引は裏のキューで `Documents/notes/*.json` を読み、更新日時が変わったファイルだけ読み直す。打ってから0.15秒待って裏で探し、古い問い合わせの結果は捨てる。
- 下の帯の読み取りボタン（`text.viewfinder`）で、まだ文字の無い写真・PDF・手書きのページを、ノート内検索と同じ `PageTextIndex`（端末の中だけ）で読む。読んだ文字は `Library/Caches/global-search-ocr.json` に覚え（ノートの JSON には書かない）、手書きを書き足すと読み直す。今のアプリの「テキストを取り込む」（家のサーバーの AI）は使わない。
- 入口: `GlobalSearchViewController(store:cards:open:openCard:)`（ナビゲーションに積む）か `GlobalSearchViewController.makeNavigation(...)`（シート）。結果をタップすると `open(ノートの id, ページの番号)`。
- 新しいファイル: `GlobalSearch/GlobalSearchModel.swift`（探す対象・並べ方・切り出し・最近の検索）、`GlobalSearch/GlobalSearchIndex.swift`（索引・読み取った文字の覚え）、`GlobalSearch/GlobalSearchOCRRunner.swift`、`GlobalSearch/GlobalSearchViewController.swift`、テスト `Tests/GlobalSearchTests.swift`（`xcodegen generate` が要る）。
## 秘書の画面

- 今のアプリの「秘書の画面」（`secretary_screen.dart`・`secretary_service.dart`・`secretary_actions.dart`・`secretary_snapshots.dart`・`secretary_dock.dart`）を移した。ファイルは `NotesApp/Secretary/` にまとめてある。
- 会話: メッセージアプリのような吹き出し（自分は右の青、秘書は左の灰色、Claude Code とのやり取りは藍色）。日付の区切り、「送信済み・考え中…」「まだ届いていません」「秘書が返事をしていません（90秒）」、前の日を読み込む（7日まで）、長押しでコピー・もう一度送る。iPad のキーボードは Enter で送り、Shift+Enter で改行（日本語の変換中は送らない）。
- 上の知らせ: サーバー未設定・秘書が止まっている（10分）・届いていない、claude.ai のログイン承認（5分以内・4桁のコード）、秘書からの依頼のカード、承認待ち（シートで OK / やめる。どちらも確かめてから）、朝・夜の報告、今日の声かけ（「元に戻す」つき）。下の切り替えで「秘書がやったこと」（日ごと。戻す依頼は確かめてから。3分待って結果を見る）。
- 秘書に頼まれた命令（`secretary:appcmd:*`）: 読むだけの命令（ノートの一覧・中身・端末の一覧・画面を開く）はその場で動く。データを変える命令（ノートを作る・改名・移す・教科・ゴミ箱・戻す、ページの追加・複製・削除・並べ替え、テキストボックスの追加・修正・削除、アウトラインの追加・改名・削除、控えに戻す）は確認のカードになり、本人が「実行」を押すまで何も変えない。消す・ゴミ箱へ入れる・控えに戻すは、もう一度たずねる。「やめる」は秘書に「本人がやめました」と返す。
- 実行の前に控え（`secretary:appsnap:<id>`）を取り、結果（`secretary:appres:<id>`）に `inverse`（`restore_snapshot`）を付ける。形は今のアプリと同じなので、どちらのアプリでも戻せる。この端末で実行したものは「秘書がやったこと」の上に出て、そこから戻せる（戻したことも、さらに戻せる）。秘書が作ったノートは、戻しても消さずにゴミ箱へ入れる（`trashed`）。
- 命令は定義（名前・説明・引数の型・読むだけか）と実行のしかたを分けた表（`SecretaryActionRegistry`）。一覧は `secretary:appActions`（`version` は一覧の指紋）に書く。定義だけ・実行だけを差し替えられる。
- 通り道は `SecretaryTransport`（読む・書く・頭で一覧）。今は家のサーバーの kv（同期と同じ表・同じ record id）を使う `HomeKVSecretaryTransport`。秘書を別のしくみへ移すときは、この約束を満たす型を作って `SecretaryEnvironment(makeTransport:)` に渡す。アプリが書くのは `secretary:chat:{日付}:user`・`secretary:decisions`・`secretary:appActions`・`secretary:appres:*`・`secretary:appsnap:*`・`secretary:presence:*` だけ。
- サーバーの場所と合言葉は、秘書の画面のメニュー「秘書のサーバーの設定」で本人が入れる（既定は空。合言葉はキーチェーン）。空のままなら、端末の中の写しだけを見られる。送れなかった発言は端末にためて、つながったら送る。
- 画面の右下に秘書ボタン（印・新しい声かけの1行・考え中の動き・ペンシルでは開かない）。設定で隠せる。
- つなぎ方（外枠で）: `let env = SecretaryEnvironment.bootstrap(store: store)`、一覧や編集画面で `Secretary.installDock(in: vc, environment: env)`（または `Secretary.present(from: vc, environment: env)`）。命令 `open` は `env.openHandler = { args in ... }` で画面を開く。秘書がノートを書き換えたら `.secretaryDidEditNote`（`userInfo["id"]`）が来るので、開いている編集画面は読み直す。
- 声で入力: 入力欄の左のマイクで、話した言葉を入力欄に入れる（`SecretaryDictation`。録音の文字起こしと同じ SFSpeechRecognizer。端末の中で認識できる時は端末の中だけ。送るのは本人。授業の録音中は使えない）。
- 長い命令の途中の知らせ: 実行中の命令を画面の上の帯に出し（「PDF を読んでいます（25/300）」）、結果のキーにも `running` と `progress` で書く。
- まだ無いもの: 小さな秘書の窓。
- 新しいファイル: `NotesApp/Secretary/*.swift`、`Tests/SecretaryTests.swift`。`xcodegen generate` が要る。
## 段3: 古文・漢文・参考書・学習ガイド（`NotesApp/Kobun/`）

- 古典文法（助動詞・敬語・識別・助詞の41項目）と漢文の句形（再読文字など8分類・54項目）の辞典。中身は今のアプリの `kobun_grammar.dart`・`kanbun_grammar.dart` と同じで、`Kobun/Resources/*.json` に入れてある。Dart 側を直したら `python3 tools/kobun_to_json.py` で作り直す。
- 一覧は設定アプリのような角丸のリスト。何も打っていないときは分類ごと、打つと近い順（見出しの一致 → 見出しの一部 → 検索語 → 表の中身。カタカナ・ひらがな、空白の違いは見ない。今のアプリの `searchKobunEntries` と同じ点数）。右上のメニューで分類を絞る。
- 項目の画面: 活用表・意味の表を画像ではなく文字で描く（ダークモード・文字の大きさに合う。列が多くて入らない幅は横にスクロール）。下のツールバーの「表を貼る」（今のアプリと同じ見た目の白地の表の画像）と「文字で貼る」（テキストボックス）。右上から文字・画像のコピーと共有。
- 引く関数: `KobunDictionary.conjugation(of: "ず")`（接続・型・6つの活用形・補助活用）、`formsMatching("ぬる")`（どの助動詞の何形か）、`entry(named:)`、`search(_:category:)`。
- 参考書: PDF を取り込んだノートを参考書に登録し、本のページ番号で選んだページ（見開きは左右の片方）を今のノートに貼る。ページ番号は Vision で端末の中で読み、本のページ ↔ PDF のページの対応表をつくる（読めないページは前後から推定、抜けたページは「なし」、見開きの左右の番号で右開きの本も見分ける）。半ページずつずらす・手で直す・予備の対応・見開きの中央の位置・対応表の一覧と修正。
- 参考書の入口: 編集画面の「⋯ ＞ 古典」の「参考書（文法書）のページを貼る」「参考書の設定」。前は古典のノートだけだったが、どのノートでも出す。編集画面のツールバーに置くボタンは `KobunTools.refBookAction(document:presenter:store:isBusy:pasteImage:)`（`UIAction`）か `refBookBarButtonItem(...)` で作れる（古典のノートだけに置くなら `KobunTools.isClassical(document)` で見分ける）。
- 文法の項目 ↔ 文法書のページ: 古典文法・漢文の句形の項目の画面の下のツールバーに「文法書のページ」（`book.pages`）。押すと参考書のシートが開き、貼るとその本と本のページを項目ごとに覚える（辞典の種類＋見出しで。UserDefaults `kobunRefBookLinks` の小さな JSON `{"kobun|む(ん)": {"book": 本の id, "page": 42}}`。`refBooks` の形は変えない）。次からはその本・そのページが入った状態で開く。項目の見出しの下に「文法書 p.42（本の名前）」を出し、タップで「p.42 を貼る」「ページ番号を変える…」「本を変える」（本が2冊以上のとき）「結びつきを外す」。一覧の行にも「文法書 p.42 ·」と出す。貼ると辞典のシートも閉じる（「表を貼る」と同じ）。
- 参考書の保存は今のアプリの kv `refBooks`（`{"books": [...], "updated": ...}`。行は `[本, PDF, 側, 印]`）と同じ形で UserDefaults に置く。最後に使った本は端末ごと。低電力モードでは対応表づくりを止める。
- 参考書の同期: `Sync/RefBookSyncBridge.swift` が家のサーバーの kv `refBooks` とつなぐ（`HomeSyncController` が起動時に受け口を付ける）。この端末で登録・編集・削除すると丸ごと送り（送り待ちの印 `refBooksUnsent`）、届いた値は `updated` がこちらより新しいときだけ使う（Dart の compareTo と同じ並び）。今のアプリが送った値は、数が Double でも、印の無い行・null の項目・本でない値が混ざっていても、今のアプリと同じ読み方で読む（`rtl` は true のときだけ）。
- 学習ガイド: ノートの `studyGuides`（今のアプリが AI で作って保存したもの）を一覧で読み、Markdown（見出し・箇条書き・番号・引用・コード・表・太字など）を文字で組んで出す。削除もできる。「AIで学ぶ」の「学習ガイド」から、このページだけ・ノート全体の範囲で AI に作らせて `studyGuides` に足す（今のアプリの `generateStudyGuide`）。
- 入口: `KobunTools.menu(...)`（古典文法・漢文の句形・参考書・学習ガイドのメニュー）、`KobunTools.refBookAction(...)`、`KobunGrammarViewController.make(kind:handlers:)`（`KobunPasteHandlers.refBookSheet` で文法書のページのシートを渡す）、`RefBookPasteViewController.make(...)`（`initialBookID`・`initialPage`・`onPasted` で始める本とページ・貼った本とページ）、`StudyGuideListViewController.make(document:onDelete:)`。
- テスト: `Tests/KobunTests.swift`（辞典・活用・検索・貼る形・学習ガイド）、`Tests/RefBookTests.swift`（ページ番号・対応表・場所・保存・今のアプリの値の読み込み・送る分・項目と文法書のページの結びつき）。新しいファイル `Kobun/RefBookLink.swift`・`Sync/RefBookSyncBridge.swift`。`xcodegen generate` が要る。
## 段4: 通知・朝の音声・Podcast・テーマ・共有シートからの取り込み
- 設定の画面 `Settings/SettingsViewController`（`SettingsViewController.make()`）: 外観（テーマ）・通知・朝の学校連絡・自宅サーバー・省電力の様子を、設定アプリのような角丸のリストにまとめた。
- 通知（`Notify/ReminderSchedule.swift`・`NotificationService.swift`）: 今のアプリと同じ決まり。毎日の「今日の復習」（既定 20:00・オフ。毎日くり返しの通知）と、学習マネージャーの予定（今日・明日・あさっての、これから始まる時間帯ごとに「N分前」。済んだ時間帯は出さない。時刻の無い最優先は 20:00 に1回。番号 100〜199）。起動しただけでは許可を求めず、オンにした時に求める。設定は `notification_settings`（同じキー）。予定は `AgendaNotificationSource`（`AgendaHub` がなる。段4-1 の「予定の通知」）。
- 朝の学校連絡（`MorningAudio.swift`・`MorningAudioViewController.swift`）: 家のサーバーの kv `morningAudio` と blobs から取る。直近7日分を選べる・15秒戻る・30秒進む・×1.0/1.25/1.5・前回の位置から（残り10秒未満なら頭から）。端末に7日分まで。朝の提案（4時〜正午・「あとで」は3回まで・「聞く」「今日はいい」はその日覚える）は `MorningAudioPrompt.presentIfNeeded(from:)`。再生は AVAudioPlayer（話し声の再生・消音スイッチでも鳴る）。
- Podcast（`PodcastService.swift`・`PodcastViewController.swift`）: 形式・長さ・範囲（全ページ30枚まで／今のページ）・話してほしいことを選び、`/ai/podcast` へ送る。8秒ごとに進み具合を聞き、できたら `PodcastAudioSink` に渡す（録音の一覧が無い間は Application Support/podcasts/<ノートid>/ に置く）。閉じても次に開いた時に続きを待つ（`podcastJobs`）。
- 自宅サーバー（`NotifyServer.swift`・`Settings/HomeServerSettingsViewController.swift`）: URL・AI の合言葉・同期の合言葉は本人が入れる（既定は空）。URL は端末の設定、合言葉はキーチェーン。
- テーマ（`ThemeService.swift`・`ThemeSettingsViewController.swift`）: システムに合わせる・ライト・ダーク（今のアプリと同じ `theme_mode`）と強調の色（`theme_accent`）。すべてのウインドウの `overrideUserInterfaceStyle`・`tintColor` に当て、選ぶとすぐ変わる。
- 省電力（`PowerSaver.swift`）: 低電力モードで電源につながっていない時だけ「節約中」。変わったら `PowerSaver.didChange`。
- 共有シートからの取り込み（`SharedInbox.swift`・`SharedContentImporter.swift`・`SharedImportCoordinator.swift`）: 今のアプリの Share Extension と同じ App Group の受信箱（`PrintNoteIntegration/Manifests`・`Payloads`）を、前面に来た時と `printnote://` で開かれた時に読む。アプリに直接渡されたファイル（`onOpenURL`）も取り込む。画像は1枚1ページ、PDF は1ページずつ画像、URL・テキストは 1600×2100 の紙に描いたページ（27行ずつ・`\f` で区切る・最初のページの `txt` に原文）。取り込めた項目だけを受信箱から消し、送り先のノートが消えていれば新しいノートにする。
- テスト: `Tests/ReminderScheduleTests.swift`・`ThemeServiceTests.swift`・`MorningAudioTests.swift`・`SharedImportTests.swift`。`xcodegen generate` が要る。
- 共有シートの「ノートに送る」（Share Extension・ターゲット `PrintNoteShare`、`com.kokitezuka.printnote.notes.share`）: `ShareExtension/ShareViewController.swift`（小さなシート。何を送るか・ノートの名前（なくてもよい）・キャンセル／送る）と `ShareExtension/ShareAttachment.swift`（型の見分け・1つずつ写す）。受信箱に書くのは `NotesApp/Notify/SharedInboxWriter.swift`（`SharedInbox.swift` と一緒にアプリと拡張機能の両方に入れる）。ファイルはメモリに読まず `Payloads/` に写し（写す間は `.<id>.partial`）、まとまりを写し終わってから `Manifests/<id>.json` をまとめて書く（`commit`）。キャンセル・失敗はファイルを消す（`discard`）。途中で終わった1日より古い残りは次に開いたときに消す（`sweepOrphans`）。アプリは次に前面に来たときに取り込む（拡張機能からアプリは開かない）。
- App Group `group.com.kokitezuka.printnote`: アプリ（`NotesApp/PrintNoteNotes.entitlements`）と拡張機能（`ShareExtension/PrintNoteShare.entitlements`）の両方。署名に Apple ID（Xcode › 設定 › アカウント）が要るので、いつもの `project.yml` には入れず `project-share.yml` に分けた。使う時は `xcodegen generate --spec project-share.yml` で作り直す。App Group が無い組み立てでは受信箱は使わない（`SharedInboxStore` が nil を返す）。今のアプリ（Flutter）も同じ App Group なので、両方入っていると先に開いた方が取り込む。
- テスト: `Tests/SharedInboxWriterTests.swift`（書いたものを SharedInboxStore が読める・消せる・名前・残りの片付け）。
- 録音の再生はロック画面・コントロールセンターに出し、再生・一時停止・15秒送り／戻し・位置の移動ができる（`Recording/RecordingNowPlaying.swift`）。
- まだ: ウィジェット・自宅サーバーの独自のルート証明書・複数の URL の切り替え。共有シートで送り先のノートを選ぶこと（今はいつも新しいノート）。
## 段3-6f: 苦手の記録・暗記・ノートの単語帳・書き出し

- 単語帳の一覧の右上（`chart.bar.xaxis`）で「苦手の記録」（今のアプリの弱点ダッシュボード）。単語帳のカード（「もう一度」2回以上でまだ定着していない）、ノートの暗記マーカーの付箋（`ng` が1回以上）、ノートの AI 問題（`aiQuizzes` の `ng` が1回以上）を集める。
  - 上に3つの数、教科別（Swift Charts の積み上げ棒と行）、最近2週間の暗記（ノートの `reviews` を日ごとに正解・まちがい）、苦手の多いもの（まちがえた割合＋最後にまちがえたかで並べる。15件、続きは「ほかの n 件」）、単語帳別、フォルダ別。
  - カードをタップすると、その束の苦手をめくる（タップしたカードから）。付箋はノートを開く（つなぎ口 `onOpenNote`。無ければその付箋だけ暗記）。
  - 右上の … から「苦手な付箋をめくる」（全部のノートの苦手な付箋を、苦手の順に暗記）と「苦手を書き出す」。
- 暗記（`StickerQuizViewController`、今のアプリの `quiz_screen.dart`）: 付箋の周りを切り抜いた絵を隠して出し、タップ・スペースで答え、4段階（1〜4）で答える。見せた付箋をもう一度タップすると×。終わると ○の数とまちがえたところ、「まちがえた付箋だけもう一度」「最初からもう一度」。答えは付箋の記録（`ok`・`ng`・`lw`・`at`・`due`・`fs`・`fd`・`cs`・`reps`・`lapses`、FSRS は今のアプリの `srs.dart` と同じ）と暗記の記録 `reviews`（`sid`・`pid`・`label`・`at`・`ok`・`g`）に書く（`NoteStickerReview`）。
- 暗記の途中経過（`QuizProgress`、今のアプリの `quiz_progress.dart`）: 周の並び・答え・×・位置・何周目かを24時間残す。家のサーバーの kv `quiz:<キー>` と同じ形（送る分は `QuizProgressStore.pendingKv()`、受け取りは `applyKv`。同期は `QuizProgressSyncBridge`）。保存が無ければ、直近6時間の暗記の記録（30分以上あいた所より後）から続きを組み立てる。
- 苦手の書き出し（今のアプリの `exportWeakPoints` とその結果のシート）: まちがえた付箋のあるページの絵（隠す範囲に番号付きの赤い枠）と `prompt.txt` を一時フォルダに作り、プロンプトのコピー・共有シート（ファイルに保存・AirDrop）・Claude.ai を開く。単語帳の苦手なカードもプロンプトに入る。1冊の画面の書き出しメニューからは、その束の苦手なカードだけ。
- ノートの単語帳（`VocabularyViewController`、今のアプリの `vocabulary_screen.dart`）: 単語・読み・意味・例文と元のページ。＋で追加、タップで編集、スワイプ・長押しで削除（下の「元に戻す」・⌘Z）。… から「カードにしてめくる」（束 `vocab-<ノートid>`、カード id は `束:0:<単語id>` なので学びのたねにも書き出せる）。保存はノートの `vocabulary`（今のアプリと同じキー）。
- キーボードで答える（`TypedAnswerViewController`、今のアプリの `typed_answer_screen.dart`）: 題ごとの入力欄（自動修正なし）、英作文・和文英訳の語数、書きかけを `typedDraft:<id>` に残す、空欄の確認、提出。問題の中身と提出は呼ぶ側が渡す（「問題」の段でつなぐ）。
- 新しいファイル: `Cards/WeakPoints.swift`、`Cards/WeakPointCharts.swift`、`Cards/WeakPointDashboardViewController.swift`、`Cards/WeakPointExport.swift`、`Cards/QuizProgress.swift`、`Cards/StickerQuizViewController.swift`、`Cards/NoteVocabulary.swift`、`Cards/VocabularyViewController.swift`、`Cards/TypedAnswerViewController.swift`、`Tests/WeakPointTests.swift`、`Tests/QuizProgressTests.swift`。`xcodegen generate` が要る。
- ゴミ箱・消したノート: 付箋・AI 問題・暗記の記録は集めない（ゴミ箱かどうかは本棚と同じ `isTrashed`）。ノートの AI のカードの束（`chat-<ノートid>`）も、元のノートがゴミ箱にある・もう無い時は一覧・数・単語帳別に出さない（`WeakSourceFilter`）。開く前にファイルの印を見直し、出ている間に本棚・同期・秘書でノートが変われば読み直す。消されたノートには暗記の答えを書かない（よみがえらないように）。テストは `Tests/WeakPointTrashTests.swift`。
- まだ: 家のサーバーとの同期。

## 段3-6g: 学習の入口（AI 問題を解く・今日の復習）

- 編集画面の「⋯ › 覚える」: ノートの単語帳・暗記マーカーをめくる・苦手だけめくる・**AI問題を解く**・苦手を書き出す（「機能を探す」⌘K にも自動で載る）。
- AI問題を解く（`AIStudy/AIQuizPracticeViewController.swift`）: このノートの `aiQuizzes` を「全部・まちがえた問題だけ（苦手の度合いの順）・まだ解いていない問題」かセットごとに、4択クイズかフラッシュカードで解く（今のアプリの openAiStudy）。記述問題（`aiWritten`）のセットは AI が添削する。答えは今のアプリと同じ ok・ng・lw・at に書くので、苦手の記録と次の問題づくりにそのまま出る。問題が無ければ「AIで学ぶ」から作る。選び方・採点・記録は `AIStudy/AIQuizPractice.swift`。
- 今日の復習（`Cards/TodayReviewViewController.swift`、サイドバーの「学習」の先頭）: 全部のノートの期限の来た暗記マーカー（期限の無いものが先・まちがえた数の多い順、次に期限の古い順、30問。今のアプリの `_dueTargets`）と、全部の単語帳の今日の復習（`CardStore.select(.due)`。消した・ゴミ箱のノートの AI の束は入れない）を1つの画面に。教科別の数から、その教科の分だけも始められる。暗記マーカーは最後まで答えると今日は済み（`TodayReviewDoneStore`、日付が変わると戻る）、途中で閉じたら今日のうちは続きから（`QuizProgress.keyForToday`）。今日の分が無ければ次の復習の日を出す。組み立ては `Cards/TodayReview.swift`。
- 見た目: どちらも角丸のリスト。ドット（黒）では黒の地・タイルの面・「01 ・」の見出し・点の数字。4択・記述の画面もドットではタイルの面にした（`AIStudyStyle.background`・`cardBackground`）。
- 新しいファイル: `AIStudy/AIQuizPractice.swift`・`AIStudy/AIQuizPracticeViewController.swift`・`Cards/TodayReview.swift`・`Cards/TodayReviewViewController.swift`、テスト `Tests/StudyEntryTests.swift`。`xcodegen generate` が要る。

## まとめのブランチ（duet/native-notes-all）

段3の機能を別々に書いた14本（ペン・目次・履歴とロック・本棚・同期・録音・AI 2本・予定・全体の検索・秘書・古文・通知・苦手）を1本にまとめ、画面につないだもの。

- 起動: `AppServices`（NotesApp/AppServices.swift）が予定・秘書・同期を1つずつ作り、通知・テーマ・省電力・Podcast の待ちを始める。裏へ回る時・戻った時の処理もここ。
- 一番上の画面: `LibrarySplitViewController`（左にサイドバー、右にノートの格子）。
- 一覧のバー（左）: すべてを検索・学習マネージャー・秘書・設定。
- 編集画面のバー（右）: 録音・AI（押すと質問、長押しで書き換え・AIで学ぶ・翻訳・設定）・ノート内検索・目次・ページ一覧・「…」（ノートの単語帳・暗記マーカーをめくる・苦手だけ・AI問題を解く・苦手を書き出す・Podcast・古典・ページへ移動）。
- 題名のメニュー: 名前の変更の下に「履歴に保存」「履歴から復元…」「ロック」。
- ロックしたノートは、一覧・検索・苦手の記録のどこから開いても Face ID などで確かめる（List/AppNavigation.swift）。
- ノートを完全に消す時は、同期・録音・履歴・ロックの後片付けをしてから消す（`AppServices.noteWillDelete`）。
- 同期・秘書がノートを書き換えたら、一覧と開いている編集画面はファイルから読み直す。
- Info.plist に Face ID・マイク・音声認識の説明、裏での音声、`printnote://`、画像・PDF・テキストを開く設定を足した。

まだのこと:
- 接続先の設定が「自宅サーバー（朝の音声・Podcast）」「ノートの同期」「AI」「秘書」で別々（設定の画面の「接続」に並べてある）。1つにまとめるのは次の段。
- 共有シートの拡張（Share Extension）と App Group は入れていない（無くても落ちない）。
- Mac でまだ一度もビルドしていない。`xcodegen generate` の後、ビルドと ⌘U で出たエラーを直す。

## 機能の置き場所（迷わないための決まり）

- 表に出すのは、書いている間に何度も使うものだけ。ほかは「⋯」に、いつも同じ順の見出しで入れる。
- 名前で探す「機能を探す」（⌘K、または「⋯」のいちばん上）。画面の本物のメニューから一覧を作るので、機能を足しても自動で載る（List/FeatureFinder.swift）。
- 編集画面
  - 左: 元に戻す・やり直す。題名のメニューに、名前の変更・履歴・ロック。
  - 真ん中: ペン・消しゴム・投げ縄・テキスト ／ 暗記マーカー・見せる隠す ／ ＋（写真・ファイル・カメラ・定規）。
  - 右: 検索・ページ（長押しで目次・ページへ移動）・AI・⋯。録音中だけ録音の印が増える。
  - AI（長押し）: AIに質問 ／ 囲んで質問（⌘⇧A）／ エージェントに頼む（⌘J）／ 書き換え・学ぶ・翻訳 ／ エージェントの履歴・変更を戻す・AIの設定。AI はここに集める。
  - 投げ縄（長押し）: AIに聞く（囲んで質問）。
  - Apple Pencil を握る: ペン先の横にパレット（ペン・消しゴム・投げ縄・暗記マーカー・テキスト・囲んで質問・戻す）。
  - ⋯: 機能を探す ／ 覚える（単語帳・暗記マーカーをめくる・苦手だけ・AI問題を解く・苦手を書き出す）／ 録音 ／ 作る（Podcast）／ 古典 ／ Apple Pencil の設定。
- 本棚
  - サイドバー: 学習（予定と課題・秘書・今日の復習・単語帳・苦手・エージェント）／ ライブラリ（すべて・お気に入り・未分類・ゴミ箱）／ フォルダ（見出しに＋）。右上に設定。
  - 一覧の上: 並べ替え・選択・新しいフォルダ・⋯ ｜ 新規（いちばん右）。題名の下にいつも検索の欄（右の印で本文・手書きも検索）。下の「ホームのボタンの並びを今のアプリに戻す」を見る。
- 設定: つなぐ先（家のサーバーは1画面）／ 外からの操作（ショートカット・URL）／ エージェント（任せる範囲）／ AIの答え方 ／ Apple Pencil。

## 秘書の「外から編集する口」を広げた

秘書が使えるアプリの命令を 21 から 83 に増やした（`NotesApp/Secretary/`）。くわしい一覧・控えの形・確認のしかたは [docs/AGENT-API.md](docs/AGENT-API.md)。

- 読む: ノートの中を探す・ページ1枚・しおりと目次・文字の書き出し・フォルダ・教科・束とカード・予定・目標・単語帳・録音の一覧。
- 変える: ノートの複製とまとめ・お気に入り・右とじ、フォルダ（作る・名前・移す・色・お気に入り・消す）、用紙と背景、手書きを消す、画像（貼る・動かす・外す）、暗記付箋、文字の書式、目次（題・作り直し・章を足す・外す・まとめる）、PDF の取り込み（新しいノート・既存のノートに足す。`blob` か `data`）、単語帳、単語カード（束・カード・まとめて足す・移す・進み具合・テスト範囲）、予定の印、目標。
- まとめて実行（`batch`）: いくつかの命令を確認1回・戻す1回で。途中で失敗したらそこで止めて、どの手順かを返す。
- データを変える命令は、どれも実行の前の中身を控えに取るので `restore_snapshot`（記録の「戻す」）で戻せる。消す命令はカタログで `destructive: true`。
- 外枠でつなぐこと: 本棚の画面が持っている `FolderStore` を `SecretaryResources.folderStoreProvider` に渡し、`.secretaryDidEditFolders` を受けたらフォルダを読み直す。つなぐまでは、秘書はフォルダのファイル（`library/folders.json`）を直接読み書きするので、本棚の画面を開いたままだと、画面が次にフォルダを変えた時に秘書の変更を上書きすることがある。
- 試験: `Tests/SecretaryMoreActionsTests.swift`（メモリだけのノート・フォルダ・カード・予定で。通信はしない）、`Tests/SecretaryPDFTocActionsTests.swift`（PDF・目次・途中の知らせ）。
- 新しいファイル: `NotesApp/Secretary/SecretaryPDFTocActions.swift`・`SecretaryDictation.swift`。`xcodegen generate` が要る。
## エージェント（アプリの中で実際に操作する AI、duet/native-notes-agent）

「このノートを整理して」「大事なところをカードにして」のように頼むと、AI が秘書の命令を道具として使い、ノート・ページ・テキスト・しおり（と、命令の表にあるカード・予定・フォルダなど）を実際に作ったり直したりする。今のチャットより広い権限で動くが、変えたものはすべて履歴から元に戻せる。

- 入口: `NoteAgent.make(context:)`（シート）、`NoteAgent.makeHistory()`（変更の履歴）、`NoteAgent.makeSettings()`、`NoteAgent.undoLast()`（いちばん新しい依頼をまとめて戻す）。`AgentContext(noteID:pageIndex:selectedText:)` だけ渡せば、ほかの部品（秘書と同じノートの置き場所・命令の表・自宅サーバーの AI・履歴）はアプリの本物を使う。
- 流れ（`AgentEngine`）: 依頼・いまの状況（今日・開いているノートとページ・選んだ文字・権限）・命令の一覧・決まった返事の形 `{"say":…,"actions":[{"name":…,"args":{…}}],"done":…}` を1つの依頼文にして AI に送る。読むだけの命令はすぐ実行して、結果（長ければ切る）を次の番で AI に渡す。1依頼で最大8回、1回の返事で最大6個の命令。止めるボタンで、考えている途中でも確認待ちでもすぐ止まる。
- 命令の一覧は `SecretaryActionRegistry.standard()` から毎回読む（名前を決め打ちしない）。秘書の表に命令が増えれば、エージェントもそのまま使える。端末を選ぶ命令（`needsDevice`）と `restore_snapshot`・`devices_list` は渡さない。
- 返事の読み取り（`AgentReplyParser`）: ```json のコードブロックの中でも、前後に文があっても、末尾のカンマが残っていても読む。読めなければ文をそのまま見せて、何も実行しない。
- 任せる範囲（設定 `notes.agent.permissionMode`）:
  - 読むだけ: 何も変えない（変える命令は断って、理由を AI に返す）。
  - 1つずつ確認（既定）: 変える命令はすべて、会話の中の「実行 / やめる」を押してから。
  - 任せる: ふつうの変更は自動。消す系（`destructive`）と、控えを取れない（戻せない）変更は確認する。
  - 全部任せる: すべて自動。消す系・戻せない変更が入るときは、依頼ごとに1回だけ警告する。
  - 「やめる」を押したら、その依頼はそこで止める（あとの命令は実行しない）。
- 元に戻す（`AgentHistoryStore`）: 変える命令を実行する直前に、命令の計画の `capture` から `SecretarySnapshots.capture` で控えを取り、記録（依頼の id・命令・説明・時刻・控え）を Application Support/Agent/history.json に残す（最大300件、控えの合計40MBまで）。1つずつ「元に戻す」（戻す直前の中身を取っておくので「やり直す」もできる）、「この依頼をまとめて戻す」（新しい順に当てる）。秘書と同じ置き場所に書くので、開いている編集画面と一覧はファイルから読み直す。読む・書く直前に `DocumentStore.flushAndWait()` で編集画面の保存を書き切る。
- 画面: `AgentViewController`（メッセージのような吹き出し、実行した命令は SF Symbol つきの小さな行で「何が変わったか → 結果」、確認は「実行 / やめる」の行、頼み方の候補、題名のメニューで任せる範囲と新しい会話、右上に履歴と設定）、`AgentHistoryViewController`（依頼ごとの区切り・スワイプと長押しで元に戻す / やり直す）、`AgentSettingsViewController`（任せる範囲・履歴・AI サーバー）。
- 新しいファイル: `Agent/AgentModels.swift`、`Agent/AgentReplyParser.swift`、`Agent/AgentPrompt.swift`、`Agent/AgentHistory.swift`、`Agent/AgentEngine.swift`、`Agent/AgentViews.swift`、`Agent/AgentViewController.swift`、`Agent/AgentHistoryViewController.swift`、`Agent/AgentSettingsViewController.swift`、`Agent/NoteAgent.swift`、`Tests/AgentEngineTests.swift`。`xcodegen generate` が要る。
- ページの絵を見る（`Agent/AgentPageLook.swift`）: 依頼の最初の番に、見ているページの絵（背景・手書き・貼った画像・テキストを重ねたもの）を1枚つける。AI はエージェントだけの道具 `look_at_pages`（`pages` に番号・配列・"3-5" など、`note` は省略可）でほかのページを頼め、その絵を次の番の依頼の `images` につける（1回に4ページ、1つの番に6枚まで。絵はその番だけ）。読むだけなので、どの任せる範囲でも動く。絵は「ノートへの質問」と同じ `AIPageImageRenderer`（長辺1568px の JPEG、`AIImageCache` で覚える）で、裏のスレッドで描く（画面を止めない）。テストは `Tests/AgentPageLookTests.swift`。
- まだ: サーバー側の道具呼び出し（今は決まった JSON の形で命令を選ばせている）。
## エディタの道具（EditorTools/）

前のアプリのエディタの細かい道具（PARITY.md の 3.）。編集画面からは `EditorToolsController` の入口だけを呼ぶ（`NoteEditorViewController+Tools.swift`）。

- 道具の面の道具（「＋ › 道具」。この間は PencilKit のキャンバスに触れない `InkTool.overlay`。ふつうの道具を選ぶとやめる）:
  - 図形（直線・四角・円・矢印・座標軸。`ShapeTool.swift`）: ドラッグの2点で、いまのペンの色・太さで置く。保存は普通の線（描いて止めると同じ）。置いた直後は四隅・両端のつまみで大きさ・向き、上のつまみで位置を変えられる（どれも元に戻せる）。
  - レーザーペン（`LaserPointer.swift`）: 0.6秒残って0.5秒で消える。保存しない。
  - あとで質問（`QuestionMarkers.swift`）: 囲む・タップで印を付け、わからないことを打つ（空でもよい）。ページの `questions`（今のアプリと同じ形）に入れ、「授業でわからなかったこと」（`ClassQuestionStore`）にも同じ id で記録する。印のタップで書き直す・解決・削除。
  - 囲んで選ぶ（`NoteClipboard.swift`）: 線・画像・テキスト・暗記マーカーを囲んで、コピー・切り取り・画像としてコピー・色を変える・削除。
    設定（`LassoSettings.swift`。この端末に覚える）: 形（自由線・四角）と選ぶもの（手書き・画像・テキスト・暗記マーカー。最後の1つは外せない）。「＋ › 道具」・投げ縄の長押し・ツールバーのボタンの長押しから。色を変えるのは手書き（元の透明度は残す）とテキストで、ペンの色の並びか「色を作る…」。1回の操作として元に戻せる。
- 貼り付け（「＋」・投げ縄の長押し・⌘V）: このアプリの形（`com.printnote.notes.selection`）があれば一番見えているページに（元の所が見えていれば少しずらして、見えていなければ見えている所の真ん中に）、無ければクリップボードの画像を貼る。貼った画像はファイルを写して新しいキーにする。⌘C は囲んで選んだもののコピー。
- 2本指タップで元に戻す・3本指タップでやり直す（「⋯ › 指のタップ」。`EditorShortcuts.swift`）。Pencil の直後1秒は手のひらとして無視。使う間はシステムの3本指の操作を止める。
- 1文字のショートカット: P・2・E・V・S・T・R・I・M・Q（今のアプリと同じ）と L（レーザー）。文字を打っている間・ほかの画面を出している間は効かない。
- 「ページ」の長押し: 「このページを右に回す」（背景の画像を回して新しいキーで書き、線・付箋・テキスト・画像・印も回す。元に戻せる。PDF の背景のページは回せない。`PageRotation.swift`）、「ナイト表示」（この端末だけ。ページの上に白を差の合成で重ねる）。
- 描き終えた線のあとの処理（`InkGestures.swift`）: 「描いて止める」（`Pens/StrokeSnapper.swift`）が、図形にしなかったペンの線を `InkGestureController` に回す。入れ替えは PencilKit の知らせが終わった次の回りに、線が変わっていなければ `replaceDrawing` で行う（元に戻すは2回: 入れ替え→元の線）。
  - 線の種類（`InkPatterns.swift`）: ペンの設定の「線の種類」・ペンの長押しで 実線・破線・点線。描き終えた線を長さで短い線に分けて置く（破線は 太さ×3 の線と 太さ×2.2 のすき間、点線は 太さ×2.2 ごとの点。今のアプリの InkPattern と同じ）。ふつうの線として保存・同期される。種類はこの端末のペンごと（`notes.pen.patterns`。ペンの設定の形は変えていない）。
  - こすって消す: 「⋯ › 書き込み」で入れる（標準は切り）。点が12以上・長さが太さの3倍以上・向きが4回以上折り返す線を「こすり」とみなし、点の半分以上がこすりの枠（太さぶん広げる）に入る線を消す。こすりの線も残さない。
  - 丸で囲んで選ぶ: 閉じた線を描いて1.5秒以内に、その線の上を0.4秒長押しすると、丸の線を消して中を「囲んで選ぶ」と同じように選ぶ（標準は入り）。
- 文字をなぞって選ぶ（`LiveTextSelection.swift`）: 「⋯ › 書き込み」で入れている間、背景の絵のあるページに透明の面を重ね、VisionKit の `ImageAnalysisInteraction` で文字を選べる（日本語・英語。その間は描けない。上の帯の「終了」か、ほかの道具を選ぶとやめる）。Mac（Mac Catalyst）と Live Text の使えない端末では出さない。
- ペン先の位置（`PencilHoverIndicator.swift`）: Apple Pencil のホバーで、ペン先の下にいまのペンの色・太さの丸、消しゴムは輪を出す（浮いた高さのあるペンシルだけ。「⋯ › 書き込み」で切れる）。
- ツールバーのカスタマイズ（`EditorToolbarLayout.swift`）: 「⋯ › 書き込み › ツールバーをカスタマイズ…」で、真ん中に出す道具と順番、出すペンの本数を決める（この端末の UserDefaults）。`applyBarLayout` が読む。出さないペンは「⋯ › ペン」から。「＋」はいつも出る。
- テスト: `Tests/EditorToolsTests.swift`、`Tests/InkToolsTests.swift`（線の分け方・こすりの見分け・閉じた線・投げ縄の設定・色の変え方・ツールバーの並び）。新しいファイルを足したので `xcodegen generate` が要る。
- まだ: PencilKit の投げ縄で選んだものをこの形で写すこと、描いて止めて直した図形を後から動かすこと、レーザーの色・太さの設定、ハイライトの重ね方・解き直しの表示。

## 囲んで質問（CircleAsk/）

最新の Siri・「かこって検索」と同じ考え。勉強中に、ページの聞きたい所を Apple Pencil か指で囲むと、そこだけを AI に聞ける。
- 入口: AI ボタンのメニュー「囲んで質問」、⌘⇧A、投げ縄ボタンの長押し「AIに聞く」。`CircleAsk.begin(in: view, host:)` で編集画面の上に囲む面（`CircleAskOverlayView`）を重ねる。
- 囲む面: 上に「聞きたいところを囲んでください」。線は橙・桃・紫・青の色が流れる光る線で、画面の縁も光る（「視差効果を減らす」がオンなら流さない）。囲み終えると外側を暗くする。何もない所をタップ・esc・×でやめる。下線やなぞりでもよい（閉じていない線は、外側を薄くしない）。小さすぎる・ページの外だと、もう一度囲むように出す。
- 枠（`CircleAskGeometry`、純粋な関数）: 囲んだ点を host にページの画像座標へ直してもらい、点のいちばん多いページを選ぶ。点をページに収め、余白（ページ幅の2%、最小8）を足し、短い辺はページ幅の8%まで広げ、はみ出した分は切らずに内側へずらす。
- 切り抜き（`CircleAskPageRenderer`）: 枠の中だけを、背景（写真・PDF）・貼った画像・手書き・テキストボックスを重ねて、長い辺2048pxまで細かく描く（手書きは PencilKit に枠の中だけ描かせる）。囲みの外は白で薄くし（線のまわりは残す）、`AIImagePreparer` で長辺1568pxの JPEG にする。どれも裏のキュー。
- 文字: 切り抜きを Vision（日本語・英語・正確さ優先）で読む。ほかに、枠の中のテキストボックスと、もう読んである文字の配置（ノート内検索の `PageTextIndex`）の枠の中の文字、ページ全体の文字（前後の文脈）を付ける。
- 答えの画面（`CircleAskViewController`）: iPad は囲んだ所を指す吹き出し、iPhone は下からのシート。上に切り抜いた絵と読んだ文字、すぐ押せる質問「わかりやすく説明」「解き方を教えて」「要点をまとめる」「英語↔日本語」（読んだ文字で訳す向きを決める）「確認問題を作る」、下に自分で書く質問。答えは書かれていく途中から出し、続けて質問すると同じ会話の続き（サーバーが会話を忘れていたら、絵と履歴を付けて送り直す）。会話の鍵は囲むたびに新しくする。
- 答えの使い道: 「ノートに貼る」（囲んだ所の右、無ければ左・下・上に、薄い黄色のテキストボックス。Markdown の印は外す。元に戻せる）・「カードにする」（表は囲みの中の文字か質問、裏は答え。ノートの AI の束に入れる）・「コピー」。答えの吹き出しの長押しでも同じ。
- AI のサーバーが設定されていなければ、画面の上に知らせと「つなぐ先を開く」。つながらないお知らせにも同じボタン。
- 選んだ物について聞く口 `CircleAsk.ask(pageID:rect:host:sourceRect:)` もある（囲む面を出さない）。PencilKit の投げ縄の標準メニューには自分の項目を足せない（iOS 18 に公開の口が無い）ので、投げ縄からは「長押し→AIに聞く→囲む」にした。テキストボックス・画像の長押しメニューにつなぐ時はこの口を使う。
- 編集画面とのつなぎは `CircleAskHost`（点→ページの点、ページの大きさ、枠の絵、枠の中の文字、文脈、テキストボックスを貼る、カードを足す、出す画面）。
- 送り先（設定「AI」→「囲んで質問の送り先」。既定は「ノートのAI」）: 「Siri（Apple Intelligence）」を選ぶと、囲み終えたら「Siri に聞く」の画面（`CircleAsk/CircleAskSiri.swift`）を出す。アプリから Siri に質問や絵を送る公開の口は無いので、(1) 囲んだところの絵（JPEG）と読んだ文字をクリップボードに入れ、(2) iOS 18.2 からは囲んだところを `CircledAreaEntity`（AppEntity＋Transferable。JPEG と文字を渡す）にして、`NSUserActivity.appEntityIdentifier` で「画面の内容」として Siri・Apple Intelligence に見せる（活動の種類 `com.kokitezuka.printnote.notes.circle-ask` を Info.plist の `NSUserActivityTypes` に入れた）。(3) 聞き方（Siri を呼ぶ→「これを説明して」→読めなければ貼り付け）と、「ノートのAIで聞く」への切り替えを出す。Siri が画面の内容を使うかどうか・答えの中身はアプリからは決められない。
- 新しいファイル: `CircleAsk/CircleAsk.swift`（入口）、`CircleAsk/CircleAskModels.swift`（口・形・枠の計算・枠の中の文字）、`CircleAsk/CircleAskPrompt.swift`（依頼文・問い合わせ）、`CircleAsk/CircleAskImaging.swift`（描く・薄くする・Vision）、`CircleAsk/CircleAskOverlayView.swift`、`CircleAsk/CircleAskViewController.swift`、テスト `Tests/CircleAskTests.swift`（`xcodegen generate` が要る）。
## Apple Pencil Pro を握ったときのパレット（PencilPalette）

メモ・フリーボードと同じく、Apple Pencil Pro を握る（スクイーズ）と、ペン先のすぐ近くに道具のパレットが出て、そのままペンシルで道具を選べる。
- 既定は「フリーボードと同じ（Apple標準）」（`PencilPalette/SystemToolPicker.swift`）。フリーボードの握ったときの弧は PencilKit の `PKToolPicker` そのものなので、自前で描かずに `PKToolPicker` をエディタにつなぎ、iPadOS 26 の `pencilKitResponderState`（`toolPickerVisibility = .hidden`＝画面には出さず、握ると出る）で使う。弧の中身: 消しゴム ／ ペンケースのペン（同じ順・色・太さ）／ ペンケースに無い種類（ペン・サインペン・鉛筆・マーカー・クレヨン・万年筆・水彩。選ぶとその種類で描く。ペンケースには足さない）／ 投げ縄 ／ 定規、端に元に戻す・やり直す、色の輪。隅のボタン（投げ縄＋きらきら）は「囲んで質問」。
  - 道具の正はエディタ。弧で選んだ道具・色・太さはエディタに伝え（ペンなら、そのペンの色・太さを直す）、ツールバーで選んだ道具は弧の選択に写す。弧の元に戻すは、エディタの `undoManager`（ノートの線の履歴）を使う。
  - 自前の `UIPencilInteraction` が握るを受けるとシステムの弧が出ないので、この形の間は「ダブルタップだけ受ける」`PencilTapOnlyDelegate` に替える。弧にはエディタが first responder である必要があるので、テキストを打ち終えたらエディタに戻す。
  - iPadOS 26 より前、または設定で別の動きを選んだ時は、下の自前のパレットを使う。ペンの種類に「水彩」「クレヨン」を足した（保存の `k` は `watercolor`・`crayon`）。
- パレット: すりガラスのカプセル（1列に入らない狭い画面では2列の角丸）に 44pt のボタン。元に戻す・やり直す ／ ペン（最大5本。色の丸に、右下へペンの種類の小さな記号）／ 消しゴム・投げ縄・暗記マーカー（今の色）・テキスト ／ 囲んで質問。今の道具は色付きの丸で示す。
- 置き場所: ホバーしているペン先（`hoverPose.location`）の上に出す。ペンのお尻の向き（`azimuthUnitVector`。手のある側）と反対へ少しずらすので、ペン先と手にかからない。上に入らなければ下、どちらも入らなければ画面に収める（バーの下からはみ出さない）。ホバーしていない時は、最後にペンシルが触れた所か、見えている所の真ん中。
- 出方: ペン先から飛び出すような短いばね（「視差効果を減らす」がオンなら薄く出るだけ）。出た時と選んだ時に手ごたえ（`UICanvasFeedbackGenerator`。Pencil Pro はペンの中で震える）。
- 閉じる: 道具を選ぶ・外をタップ・描き始める・スクロール・もう一度握る・VoiceOver の戻る。元に戻す・やり直すは続けて押せるように閉じない。
- ペンが6本以上ある時は、今のペンと最近使ったペンを5本選ぶ（並びはペンケースの順のまま。指が場所を覚えられるように）。
- 「インクの属性を表示」（システムの設定）では、ペンの列の下に太さ（ペンの設定と同じ平方根の目盛り・よく使う3つの太さ）と濃さのスライダー。「カラーパレットを表示」ではペンの列だけ。
- 決め方（`PencilSqueezeRouter`）: 握ったときは離した時（`.ended`）だけ動く。システムの設定（設定 > Apple Pencil）とアプリの設定「握ったときの動き」（システムの設定に合わせる・いつもパレット・消しゴムに切り替え・ひとつ前の道具）を合わせる。システムが「ショートカットを実行」の時は、システムが動かすのでアプリは何もしない。ダブルタップも同じ形で「ダブルタップの動き」（システムに合わせる・消しゴム・ひとつ前・パレット・何もしない）。消しゴムに切り替えは、消しゴムの時なら前の道具へ戻す。
- ひとつ前の道具: 使った道具の履歴（`PencilToolHistory`）から。履歴が無ければ、消しゴムからは最初のペン、ほかからは消しゴム（今までの動きと同じ）。
- 設定の画面: `PencilSettingsViewController`（角丸のリスト。いまのシステムの設定を説明に出す）。設定は UserDefaults の `pencilSqueezeAction`・`pencilTapAction`（この端末だけ）。
- 新しいファイル: `PencilPalette/PencilSqueezeRouter.swift`（決め方・設定・履歴）、`PencilPalette/PencilPaletteLayout.swift`（中身の形・置き場所の計算）、`PencilPalette/PencilPaletteView.swift`（見た目）、`PencilPalette/PencilPaletteController.swift`（`PencilPaletteHost` とつなぎ・タッチの見張り）、`PencilPalette/PencilSettingsViewController.swift`、テスト `Tests/PencilPaletteTests.swift`（`xcodegen generate` が要る）。
- まだ: 弧（ペン先の周りの円弧）の並べ方、パレットの中の色の追加・編集（ペンの設定の画面で）、`prefersHoverToolPreview` のホバー中の道具の見本、「囲んで質問」そのもの（エディタ側に作る。パレットは `pencilStartCircleAsk()` を呼ぶだけ）。
## つなぐ先（家のサーバー）（`NotesApp/Settings/Connections/`）

- 同期・AI・秘書・朝の音声/Podcast のアドレスと合言葉を、設定の「つなぐ先」1か所で入れる。上に家のサーバー（アドレス・予備・合言葉・AIの合言葉・ルート証明書）、下に機能ごとの様子（共通/個別・足りないもの・確かめた結果）。欄を離れたらすぐ保存し、同期と秘書はつなぎ直す（AI と朝の音声は使うたびに読む）。
- 合言葉は2種類: 「合言葉」（`X-Printnote-Key`）は同期・秘書・朝の音声、「AIの合言葉」（`Bearer`）は AI・AIで学ぶ・翻訳・Podcast。どちらもキーチェーンだけに置き、画面では「•」。目のボタンを押した時だけ見える。記録には出さない。
- 「共通の設定を使う」機能には、共通の値を**今までと同じ置き場所**へ配る（下の表）。だから通信の部分は何も変えていない。機能を開いて切ると「個別」になり、「個別の設定（詳細）」から今までの画面（`HomeSyncSettingsViewController`・`AISettingsViewController`・`SecretarySettingsViewController`・`HomeServerSettingsViewController`）で入れる。ほかの画面で共通の機能の値を書き換えたときは「ほかの画面で別の値が入っています」と出し、「共通の値にそろえる」で戻せる。
- 初めて開いたとき: 今までの値から共通の設定を作る（アドレスは 朝の音声→同期→AI→秘書 の順で最初に入っているもの）。値が空か同じ機能は共通、違う値の機能は個別のまま触らない。共通にした機能の空いている欄だけ埋める。
- 「接続を確かめる」: 同期は `HomeSyncController.testConnection`、AI は `AIClient` の送り口で中身の無い依頼（`{}`。400/405/422 は届いたとみなす）、秘書は kv を1行、朝の音声は kv を1行・Podcast は AI と同じ。✓/✕ と短い理由（合言葉が違う・置き場が無い・証明書・つながらない など）。
- 置き場所（キーは変えていない。新しいキーは `connections.` で始まる）:

| 機能 | アドレスなど（UserDefaults） | 合言葉（キーチェーン service / account） |
| --- | --- | --- |
| 同期 | `homeSync.addresses`・`homeSync.rootCertificate`（ほかに `homeSync.enabled`・`homeSync.prefetch`） | `com.kokitezuka.printnote.homesync` / `syncKey` |
| AI（AIで学ぶ・翻訳も） | `notes.ai.baseURL`・`notes.ai.alternateURL`・`notes.ai.rootCertificatePEM` | `PrintNoteNotes.ai` / `aiToken` |
| 秘書 | `secretary.serverURL`（ほかに `secretary.deviceID`） | `com.kokitezuka.printnote.secretary` / `kvPassphrase` |
| 朝の音声・Podcast | `homeServer.baseUrl` | `com.kokitezuka.printnote.homeServer` / `syncKey`・`aiToken` |
| 共通（新） | `connections.version`・`connections.shared.address`・`connections.shared.backupAddress`・`connections.shared.rootCertificatePEM`・`connections.mode.<sync/ai/secretary/homeServer>` | `com.kokitezuka.printnote.connections` / `sharedServerKey`・`sharedAIToken` |

- 新しいファイル: `ConnectionModels.swift`（共通と個別の決まり）・`ConnectionSettingsStore.swift`（読み書き）・`ConnectionChecker.swift`（確かめ）・`ConnectionsSettingsViewController.swift`（画面）、テスト `Tests/ConnectionSettingsTests.swift`。設定の一番上の階層は「つなぐ先」1行にした。秘書の置き場所の名前（`SecretaryConnectionSettings.urlKey` など3つ）を private から外した。

### つながらないときの言い方・入口を1つに（`HomeServerProblem.swift`・`HomeNetworkMonitor.swift`・`ConnectionsEntry.swift`）

- 前の版の失敗: 時間切れ・届かない・合言葉の違いが、どれも「サーバーにつながりません（リクエストがタイムアウトになりました。）」のような技術的な文になり、つなぐ先では4つの機能が別々に赤い ✕ を出した。合言葉が2つあることも画面から分からなかった。
- `HomeServerProblem`: 失敗（URLError・HTTP の番号・`AIError`・`HomeSyncError`・`SecretaryTransportError`・`NotifyServerError`）を1つの理由（足りない・アドレスの形・オフライン・届かない・時間切れ・受け付けない・どちらの合言葉が違う・証明書・置き場が無い・混んでいる・サーバーのエラー）にし、原因とすることをふつうの日本語で返す。AI・同期・秘書・朝の音声・Podcast・予定・確かめの文は全部ここから作る。純粋な部分なので `Tests/HomeServerProblemTests.swift` で確かめる。
- `HomeNetworkMonitor`: `NWPathMonitor` で端末のネット（オフライン・モバイル回線・Wi-Fi、VPN らしいつなぎ口）を見張る。モバイル回線で VPN が見えなければ「家のWi-Fiにつなぐか、WireGuard（VPN）をオンに」と言う。VPN の見分けは推測（つなぎ口の名前が utun など）なので、はっきりしないときは両方を書く。
- つなぐ先: 全部の機能が同じ道の理由（届かない など）でつながらないときは、上に1つのお知らせ（行は灰色の印）。ネットが変わると自動でもう一度確かめる。開いたとき1回だけ自動で確かめる。合言葉の欄に「何に使うか」と「？（どこで見つかる？）」。機能の行に、どちらの合言葉を使うかと「組み込みの値を使っています」。AI を開くと「AIの答え方」（囲んで質問の送り先・返事の速さ。設定 › AI からも開ける）。
- `ConnectionsEntry`: AI・エージェント・囲んで質問・AIで学ぶ・AIチャット・秘書の「まだ使えません」と、家のサーバーにつながらないお知らせから、どこでも同じ「つなぐ先を開く」で同じ画面を開く（`NoteAI.makeSettings()` もつなぐ先を開く）。機能だけの値の画面は、つなぐ先 › 機能 › 個別の設定（詳細）に残した。
- 同期: ネットが変わったら（家の Wi-Fi に入った など）、送れていない変更を待たずに送る。届かない間の同期の設定の「エラー」は「つながるのを待っています」と静かに出す。
- 新しいファイルを足したので `xcodegen generate` が要る。
## 外からの操作（ショートカット・Siri・Apple Intelligence・printnote://）

この端末の中で、ほかのアプリや Siri からノートを読んだり書いたりする口（NotesApp/Intents/、詳しくは docs/SHORTCUTS-API.md）。

- 中身は秘書と同じ命令の表（`SecretaryActionRegistry.standard()`）を名前で呼ぶ。秘書に命令が増えると、外からも同じ名前で使える。
- ショートカット（App Intents）: 「ノートの命令を実行」（名前＋JSON、エージェント向け）・「ノートの命令の一覧」・ノートを作る・文字を足す・探す・文字を読む・開く・単語カードを足す・予定を足す（カードと予定は命令があるときだけ）。`NoteEntity` は題・教科・フォルダで選べる。Siri の言い方は `PrintNoteShortcuts`。
- リンク: `printnote://open?note=ID&page=N`、`printnote://action?name=…&args=<JSON>&x-success=…&x-error=…&x-cancel=…`（x-callback-url。結果は result・data、失敗は errorMessage・errorCode）。読み方は `ExternalURL.parse`（純粋な関数）。
- 設定「外からの書き込み」: しない / 毎回確認（既定）/ 許可する。許可するでも消す系は確かめる。リンクからの書き込みは設定にかかわらず必ず確かめ、リンクで結果を返すときは読むだけでも確かめる。ロックしたノートは外から読まない・変えない。
- 書く前に触るものの控えを取り（秘書の `SecretarySnapshots` と同じ形）、「外からの変更」（Application Support/External/actions.json、最大300件）に残す。1件ずつ元に戻せ、戻したことも戻せる。同じノートをあとで変えていたら新しいほうから。
- 画面: 設定 > 外からの操作（`ExternalAccessSettingsViewController`）、その中の「外からの変更」（`ExternalActionLogViewController`）。
- 新しいファイル: `Intents/ExternalAccessPolicy.swift`・`ExternalActionLog.swift`・`ExternalActionRunner.swift`・`ExternalURL.swift`・`ExternalConfirmationPresenter.swift`・`ExternalNoteCatalog.swift`・`NoteAppIntents.swift`・`ExternalAccessSettingsViewController.swift`・`ExternalActionLogViewController.swift`、`Tests/ExternalAPITests.swift`、`docs/SHORTCUTS-API.md`。`xcodegen generate` が要る。
- まだ: Siri の日本語の言い方は、開発の言語が日本語（project.yml の `options.developmentLanguage: ja`）でないと日本語の Siri に届かない。Apple Intelligence の「アプリの意図の型」（`@AssistantIntent` のスキーマ）にはまだ合わせていない。

## ドットのテーマ（黒）（`NotesApp/Theme/DotKit/`）
- 設定 › テーマ › スタイルで「標準」と「ドット（黒）」を選ぶ（`theme_style`、既定はドット（黒）。Apple らしい見た目は「標準」）。ドットの間はウインドウごとダーク・強調の色は赤橙（#FF5A36）の1色だけ。外観と強調の色の値は残り、標準に戻すと使う。切り替えると開いている画面がその場で描き直す（`ThemeService.didChange`）。
- 部品（`Theme/DotKit/`）: `DotTheme.swift`（色・角丸・番号の見出し `DotHeading`）、`DotFont.swift`（自分で作った 5×7 の点の文字の表と幅の計算 `DotTextLayout`、棒の点の数 `DotBarsLayout`。フォントのファイルは使わない）、`DotMatrixLabel.swift`（数字・英字を点で描くラベル。日本語などはシステムの等幅で描く。読み上げは文字のまま・`spokenText`。番号つきの見出し `DotHeadingView`）、`DotShapes.swift`（点の輪 `DotRingView`（考えている間は回る。「視差効果を減らす」では明滅だけ）、点の棒 `DotBarsView`、つや消しの角丸タイル `DotTileView`）。
- 本棚の一覧: 黒い背景にノートごとの黒いタイル（左上に番号「01」、右上にページ数「12P」を点の数字、中に1ページ目の絵）。見出しは「01 ・ノート」「02 ・フォルダ」と数。フォルダは白と灰色だけ（星だけ赤橙）。
- サイドバー: 「01 すべて」「02 お気に入り」…と番号の行（記号の代わり）、数は点の数字。選んだ行は少し明るい面。
- エージェント: 上に様子のタイル（点の輪が考えている間に回る・中にステップの数、「THINKING...」「WAIT」「DONE」を点の文字、ツールと変更の数）。吹き出しはつや消しの面、動いている途中の行は小さな点の輪。
- 苦手の記録: 上に「01 ・苦手」のタイル（合計を大きな点の数字・カード／付箋／AI の数・最近14日の暗記を点の棒、まちがえた分は赤橙）。見出しは「02 ・教科別」…、数は赤橙の点の数字。
- 書くページ（編集画面の紙・キャンバス）は変えない（ダークの時と同じ）。
- テストは `Tests/DotThemeTests.swift`。ファイルが増えたので `xcodegen generate` が要る。

## 前のアプリとの差を埋めた分（PARITY.md）

- 前のアプリ（Flutter）の機能との突き合わせは `PARITY.md`（全体でおよそ67%）。
- 学習ガイドを AI で作る: `AIStudy/StudyGuideGeneration.swift`（プロンプトは今のアプリの `generateStudyGuide` と同じ文）。「AIで学ぶ」の画面に「学習ガイド」の欄。
- 目次の AI: `TOC/TocAI.swift`（設定があれば `TocController` が自動で使う）。
- ロック画面の再生操作: `Recording/RecordingNowPlaying.swift`（`RecordingPlayer` から知らせる）。
- フォルダの AI 問題: `AIStudy/GroupQuiz.swift`（形・置き場・作り方）・`AIStudy/GroupQuizViewController.swift`（画面）・`Sync/GroupQuizSyncBridge.swift`（kv `groupQuiz:{id}`）。本棚のフォルダの「…」から開く。
- テスト `Tests/ParityPortTests.swift`。新しいファイルがあるので `xcodegen generate` が要る。
## ホームのボタンの並びを今のアプリに戻す（duet/home-layout）

本棚（ホーム）の画面の配置を、今のアプリ（Flutter の `library_screen.dart`）のライブラリに合わせた。見た目（色・点の文字・タイル）はドット（黒）のまま。今のアプリ → Swift の対応: サイドメニューの上の「プリントノート・歯車・隠す」→ サイドバーの大きな題名と右上の設定（隠すボタンはシステムのもの）／ サイドメニューの「学習（今日の予定・秘書・問題・カード…）→ ライブラリ（すべて・お気に入り・未分類・ゴミ箱）→ フォルダ（＋とたたむ）」→ 同じ順の「学習（予定と課題・秘書・今日の復習・単語帳・苦手・エージェント）／ ライブラリ ／ フォルダ（見出しの＋）」、見出しも同じ名前 ／ 上のバーの「並べ替え・選択・新しいフォルダ・その他」のまとまりと、離していちばん右の丸い新規ボタン → `topBarButtons` の同じ並び（新規は iPadOS 26 で色の付いたボタン、押すとすぐ新しいノート・長押しで用紙・フォルダ・読み込み。幅の狭い時は新しいフォルダを出さない）／ 題名の下の検索の欄（タイトル・教科・フォルダ）と右の「本文・手書きも検索」→ いつも出している検索の欄（`filter` は題名・教科・フォルダで探す）と、欄の右の印（アプリ全体の検索）／ その他のシート（弱点・通知・外観・同期…）→ 「⋯」（機能を探す・本文・手書きも検索・フォルダの中ならフォルダの操作・予定と課題・秘書・設定）／ 選ぶ時の「キャンセル ／ すべて選択」と下の操作 → 同じ置き方。Swift だけの機能（教科ごとに分ける・機能を探す・元に戻す・エージェント・今日の復習）は、近いメニュー（並べ替え・⋯・左上・サイドバー）に残した。今のアプリのホームの上の「今日」の面（予定・連続日数・復習の数）はまだ無い。テストは `Tests/AppleDesignTests.swift`（並び・検索）。
## iPad の複数ウインドウ（Stage Manager・Split View）（`NotesApp/Windows/`）
- Info.plist（project.yml）に `UIApplicationSceneManifest` › `UIApplicationSupportsMultipleScenes: true`。SwiftUI の `WindowGroup` がウインドウを作る。ウインドウごとに本棚（`LibrarySplitViewController`・ナビゲーション・選択・開いているノート）を持つ。
- 入口（`PrintNoteNotesApp.swift`）: ふつうのウインドウ（`WindowGroup`）と、ノートを開いたウインドウ（`WindowGroup(id: "note", for: String.self)`。値はノートの id）。中身は `NotesSceneView`（ウインドウ1つぶん）→ `NotesRootView`（UIKit の本棚を載せる）。
- 新しいウインドウで開く: ノートの長押しメニュー「新しいウインドウで開く」（SwiftUI の `openWindow`）。ノートを画面の端へドラッグしても新しいウインドウになる（ドラッグに `NSUserActivity` `com.kokitezuka.printnote.notes.open-note` を付ける。`onContinueUserActivity` で開く）。
- 外から来たもの: `printnote://open`・ショートカットの「開く」・共有シートの取り込み・確認の表示は、いちばん前のウインドウ（操作中 → キー → 前に出ている → 最後に前に来た）だけで扱う（`NotesWindowRouter`）。リンクのたびに新しいウインドウを作らないよう `handlesExternalEvents(preferring: ["*"], allowing: ["*"])`。
- 同じノートを2つのウインドウで: `OpenNoteRegistry` が開いているノートの最新の版を1つ持つ（画面が消えれば外れる弱い参照）。編集画面は保存のたびに `OpenNoteSession.commit` を通し、間にほかのウインドウが書いていたら、ページごとに3方向で合わせてから保存する（`OpenNoteMerge`。片方だけが変えたページ・題名・項目はその方、両方が同じページを変えたら書いた方、足したページは両方残す）。書くともう一方のウインドウが最新の版を読み直す（元に戻す履歴はその時に捨てる）。2つ目に開いたウインドウは最新の版から始める。
- 保存（`DocumentStore`）: 保存待ちをノートごとに持つ（前は1冊ぶんだけで、別のウインドウで別のノートを書くと片方の変更が落ちた）。`load` は保存待ちの版を先に返し、裏で書いている途中なら書き終わりを待つ。消したノートは保存待ちを捨て、`documentStoreDidDeleteNote` を知らせる（開いている編集画面は閉じて、もう保存しない）。
- 本棚の操作（移動・お気に入り・ゴミ箱・名前と教科・同期の切り替え）でファイルを書き換えたノートを別のウインドウで開いていれば、`noteFileDidChangeOutsideEditor` で読み直す（古い版で上書きしない）。フォルダの保存（`FolderStore`）は同じ保存先で1つを使い、別のウインドウの本棚が変わったらこちらも読み直す。
- 復元: ウインドウごとに開いていたノートを `@SceneStorage("notes.openNoteID")` に覚え、次に開いた時に開き直す（ロックしたノートは復元では開かない）。ウインドウの名前（App スイッチャー・Stage Manager）は開いているノートの題名。
- 裏へ回る時: ウインドウごとに、書きかけの文字を確定して保存を書き切る。アプリ全体（すべてのウインドウが裏）の時は今までどおり全部を書き切る（2つのウインドウの組から来ても1回だけ）。
- 新しいファイル: `Windows/OpenNoteRegistry.swift`（`OpenNoteRegistry`・`OpenNoteSession`・`OpenNoteMerge`）、`Windows/NotesWindowRouter.swift`（`NotesWindowRouter`・`NoteWindowScene`・`NotesSceneHolder`）、テスト `Tests/MultiWindowTests.swift`。`xcodegen generate` が要る。
## iPhone と Mac で動かす（`NotesApp/Platform/`）

いつもの組み立て（`xcodegen generate` → iPad へのビルド）はそのまま。署名・entitlements・App Group・拡張は足していない。

- iPhone: `project.yml` の `TARGETED_DEVICE_FAMILY` を `"1,2"`（iPhone と iPad）にした。iPhone の向きは縦と横（上下逆さは除く。`UISupportedInterfaceOrientations~iphone`）。
  - 本棚: 狭い幅ではサイドバーの一覧から押して入る1列（前から `.compact` の列がある）。大きい iPhone を横にした時・iPad の Slide Over で幅が変わった時は、開いているノートを見える側へ移す（`LibrarySplitViewController` の `UISplitViewControllerDelegate`、決まりは `SplitStackTransfer`）。
  - 編集画面: 狭い幅（`horizontalSizeClass == .compact`）では、書く道具（ペン・消しゴム・投げ縄・テキスト・暗記マーカー・＋）を下のツールバーに並べ、入らないペンは「⋯ › ペン」から選ぶ。右上は「⋯」だけにして、検索・ページ・AI・見せる隠すは「⋯」のいちばん上に入れる。広くなればバーに戻す（`applyBarLayout`）。吹き出し（検索・目次・録音・ペンの設定・囲んで質問）は、狭い幅ではシステムが下からのシートに変える。
  - 指で描く: iPhone には Apple Pencil が無いので、「指で描く」（⋯ の中・設定 › 書く）を作った。自動（既定）は iPhone と Mac でオン、iPad は今までどおり Apple Pencil だけ。オンの時は指1本で描き、2本指でスクロール・拡大する（`InkScrollPlan`）。暗記マーカーのなぞりも指で受ける。握るパレット（Apple標準の道具パレット）は iPad だけつなぐ。
- Mac（2つのやり方）
  1. **Designed for iPad（設定はいらない）**: Apple シリコンの Mac で、iPad のアプリをそのまま動かす。Xcode で `PrintNoteNotes.xcodeproj` を開き、行き先に「My Mac (Designed for iPad)」を選んで ⌘R。マウス・トラックパッドで描ける（自動でオン。マウスのドラッグは描く、トラックパッドの2本指・ホイールでスクロール）。
  2. **Mac Catalyst（Mac のアプリとして組み立てる。使う時だけ）**: `project-mac.yml` が `project.yml` を読み込んで `SUPPORTS_MACCATALYST` を足す（bundle id は `maccatalyst.com.kokitezuka.printnote.notes`。Mac では Apple ID の要らない「Sign to Run Locally」の署名）。
     ```sh
     cd native_notes
     /opt/homebrew/bin/xcodegen generate --spec project-mac.yml
     xcodebuild build -scheme PrintNoteNotes -destination 'platform=macOS,variant=Mac Catalyst' -derivedDataPath ./DerivedData
     open DerivedData/Build/Products/Debug-maccatalyst/PrintNoteNotes.app
     /opt/homebrew/bin/xcodegen generate   # iPad・iPhone 用に戻す
     ```
     署名で止まる時は Xcode › 設定 › アカウントで Apple ID を入れ、`project-mac.yml` の `[sdk=macosx*]` の4行を消して作り直す。仮の署名では、つなぐ先の秘密（キーチェーン）が保存できないことがある。
- メニューバー（Mac・iPad のキーボード）: 「新規ノート」（⌘N）・「ノート › すべてを検索」（⇧⌘F）・「設定…」（⌘,）。SwiftUI の `.commands` から、いちばん前の窓の本棚へ渡す（`AppMenuCommands.swift`）。
- iPhone の組み立て（`<iPhone の UDID>` は `xcrun devicectl list devices` で見る）:
  ```sh
  cd native_notes
  /opt/homebrew/bin/xcodegen generate
  # シミュレーター
  xcodebuild build -scheme PrintNoteNotes -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath ./DerivedData CODE_SIGNING_ALLOWED=NO
  # 実機（iPad と同じ自動の署名）
  xcodebuild build -scheme PrintNoteNotes -destination 'platform=iOS,id=<iPhone の UDID>' -derivedDataPath ./DerivedData
  xcrun devicectl device install app --device <iPhone の UDID> DerivedData/Build/Products/Debug-iphoneos/PrintNoteNotes.app
  ```
  Xcode からなら、行き先に iPhone を選んで ⌘R でもよい。
- 新しいファイル: `Platform/CompactLayout.swift`（端末の種類・指で描く設定・スクロールの触れ方・狭い画面のツールバー・2列の移し方）、`Platform/AppMenuCommands.swift`（メニューバー）、`project-mac.yml`、テスト `Tests/CompactLayoutTests.swift`。`xcodegen generate` が要る。
- まだ確かめていないこと: 実機の iPhone・Mac で一度も動かしていない。Mac Catalyst の組み立てでは、PencilKit の新しい道具パレットの型（iOS 18 の `PKToolPicker…Item`）や Apple Pencil の API が Catalyst で通るかを見る。Mac でスクロールがトラックパッドで効くかも確かめる。
## 書類スキャン・写真の切り抜きと回転・関数のグラフ・苦手ヒートマップ（duet/scan-import）

- 書類スキャン（`Import/DocumentScanner.swift`）: VisionKit の書類カメラ（四隅を見つけて台形を直し、色・白黒も選べる）。エディタの「＋ › 書類をスキャン」で今のページの後ろにページとして足し（元に戻せる）、本棚の新規の長押し「スキャンして新規ノート」で1枚1ページのノートを作る（題名「スキャン 月/日」）。Mac Catalyst とカメラの無い端末では項目を出さない（`DocumentScanner.isAvailable`）。ページにする計算は `ScanPages`。
- 写真の切り抜き・回転: 画面は `Import/ImageCropViewController.swift`（四隅・四辺のつまみ・90度ずつ回す）。つなぎは `Import/PageImageTools.swift`（「＋ › 写真を切り抜いて貼る」と、ページの画像の長押し「切り抜き・回転」「右に・左に90°回す」）。切り抜きは画素に焼き込んで新しい画像のファイルにし、90度の回転は `ImageNote.rotation` に足す（今のアプリと同じく枠の中心で回す。PDF・サムネイルも回して描く）。回した画像も、触れる所・選んだ枠・角のつまみ・大きさを変える計算が回した形に合う。計算は `Model/ImageTransform.swift`（`CropRect`・`ImageCropGeometry`・`ImageGeometry` の回転）。
- 関数のグラフ（`Graph/`）: 「＋ › 関数のグラフ」。式は `FunctionExpression`（手で書いた再帰下降の読み手。NSExpression などで実行しない。長さ200文字・入れ子48段まで）、絵は `FunctionGraph`（白地に黒・方眼・座標軸・漸近線で線を切る）、画面は `FunctionGraphViewController`（見本・「y を合わせる」・前の式と範囲を覚える）。貼るのは PNG の画像。
- 苦手ヒートマップ（`Cards/WeakHeatmap.swift`）: 「⋯ › 苦手ヒートマップ」。復習でまちがえた付箋（記録の ng > 0）の所を、まちがえた割合に応じて赤くにじませる（ページの付箋の下の層。ノートには書かない）。ノートを閉じると消える。
- エディタ本体への手入れは小さく: 「＋」の項目は `Editor/EditorInsertExtras.swift`、`insertImage`・`changePages`・`currentPageIndex` を内部公開にした。
- テスト `Tests/FunctionExpressionTests.swift`・`Tests/ImageCropTests.swift`。新しいファイルとフォルダ（`Graph/`）があるので `xcodegen generate` が要る。カメラの説明（`NSCameraUsageDescription`）は前からある。
## 本棚の追加（今日の欄・線の間隔・クイックノート・書き出しの設定・元データの zip）

- 今日の欄（「すべて」の上。`Library/TodayDashboard.swift` が数え方、`Library/TodayDashboardView.swift` が絵、`List/NotesListViewController+Today.swift` が一覧へのつなぎ）: 今日の予定の済んだ数／全部・残りの分・次にやる項目（優先度の順、左の丸でその場で済みに）、暗記マーカー・カードの今日の復習、未提出の問題、授業でわからなかったこと、いちばん近い目標まで何日。押すとその画面へ。見出しの矢印で閉じると1行だけ（この端末だけに覚える）、「⋯」の「「今日」の欄を表示」で隠せる。探している間・ほかの場所では出さない。予定・目標・問題・授業の質問が変わった時（`agendaDataChanged`・`ClassQuestionStore.didChange`）と日付が変わった時に数え直す。格子全体の見出し（`UICollectionViewCompositionalLayoutConfiguration.boundarySupplementaryItems`）なので、右上のボタンの並び（`topBarButtons`）は変えていない。
- 新しいノートの線の間隔: 用紙のシート（`Library/NewNotePaperViewController.swift`）に 4〜20mm・0.5mm きざみのスライダー（5・8・12mm の早選びも残す）。丸め方は `PageTemplate.normalizedSpacing`。
- クイックノート: 新規の長押しの2つ目。覚えた用紙に関わらず白紙ですぐ作って開く。
- 書き出し（`Library/NoteExportCoordinator.swift` に一覧から移した。1冊ずつ裏で・進み具合・キャンセル・まとめて1つの共有シート）:
  - 書き出しの設定（`Library/NoteExportOptionsViewController.swift`、設定の値は `PDF/NoteExportOptions.swift`）: ノートの長押し「書き出す › 書き出しの設定…」。範囲（すべて・ページ範囲「1-3, 5」）・形式（PDF・PNG）・書き込みを含める・背景を含める・共有か印刷。形式と含めるものは覚える。PNG は `PDF/NotePNGExporter.swift`（1ページ1枚、描く順は PDF と同じ）。
  - 元データの zip（`Import/RawNoteArchive.swift`・`Import/ZipArchive.swift`）: 今のアプリの RawExportService と同じ形（`document.json` と `images/<キー>.<png|jpg>`。このアプリのキーは拡張子つきなので `images/abc.jpg.jpg` と重ねる）。このアプリだけが足すもの: `pdf/background.pdf`・`pdf/pages.json`・`blobs/<文字の配置のキー>`。何冊もなら `notes/<番号>-<題名>/` ごと。ノートの長押し・選んだノートの「書き出す」・「⋯ › 元データ（zip）」から。読み込みは「読み込む」で .zip を選ぶ・ファイルアプリの「このアプリで開く」/共有シート（`Info.plist` の `CFBundleDocumentTypes` に `public.zip-archive`）・本棚へのドラッグ＆ドロップ（`Import/NoteArchiveImportFlow.swift`。帯に進み具合、終わりに何冊・何ページ・取り込めなかったもの）。中身を作るのは `Import/RawNoteArchiveImport.swift`: 線・付箋・テキスト・画像・質問の印をそのまま入れ、読めない部品はその1つだけ外して `importSkipped` に元の形で残す。画像のキーはいつも新しく、ノートの id は同期の版を持つ zip（このアプリの書き出し）で本棚に無い時だけそのまま（今のアプリの zip は新しい id、元の id は `importedFrom`）。同じノートがあれば「新しく取り込む／同じノートを置き換える」を聞く（置き換える前の中身は履歴へ。ロックしたノートは置き換えない）。zip-slip の名前・大きすぎる中身（zip bomb）は `ZipArchive.Reader` が入口で断る。形の詳しくは `docs/OLD-ZIP-FORMAT.md`。録音・履歴・ロック・カードは入れない。ロックしたノートは1冊なら解除してから、まとめての時は飛ばす。
  - ZIP は外の部品を使わない。書くのは圧縮なし（UTF-8 の名前）、読むのは圧縮なしと deflate（iOS の Compression）。ZIP64・暗号は読めない。
- ノートのタブはまだ（編集画面の作りを大きく変えるので今回は入れない）。
- 新しいファイル: 上の `Library/TodayDashboard*.swift`・`Library/NoteExport*.swift`・`List/NotesListViewController+Today.swift`・`PDF/NoteExportOptions.swift`・`PDF/NotePNGExporter.swift`・`Import/ZipArchive.swift`・`Import/RawNoteArchive.swift`・`Import/RawNoteArchiveImport.swift`・`Import/NoteArchiveImportFlow.swift`、テスト `Tests/ZipArchiveTests.swift`・`Tests/OldZipImportTests.swift`・`Tests/LibraryExtrasTests.swift`、`docs/OLD-ZIP-FORMAT.md`。`xcodegen generate` が要る。
## ページの見せ方（めくり方・プレゼンテーション・複製して読む・解き直し）（duet/page-modes）

- 置き場所: 「ページ」の長押しの下の段と、「⋯ › ページの表示」（同じ中身）。
- めくり方（`Editor/PageLayoutMode.swift` が計算と保存、`Editor/PageModeController.swift` が画面への当て方）: 縦スクロール（今までどおり）・横めくり（1ページずつ画面に合わせ、指で左右にめくる）・見開き（横向きの画面で2ページを綴じ目に寄せて並べる。縦向きの時は1ページずつ）。とじ方は左とじ・右とじ（右とじは次のページが左。見開きでは若いページが右）。ノートごとの値は今のアプリと同じ `pageTurn`（horizontal・vertical・twoPage）と `rtl`、決めていないノートはこの端末の既定（`notes.editor.pageTurnDefault`。前のアプリの既定は横めくりだったが、このアプリは縦スクロールのまま）。めくり方・とじ方の変更は元に戻せる。
- 作り方: 編集画面を作り直さず、ページの枠の位置だけを変える。横めくり・見開きは、画面1つぶん（× 拡大率）の枠を横に並べ、指を離したら枠ごとに止める（`scrollViewWillEndDragging`。拡大している間は自由に動かし、画面に収まる大きさに戻ったら近い枠に止める。縮小は画面に収まる大きさまで）。スクロールは今までどおり指だけなので、Apple Pencil の線を取られない。最後の枠（右とじは左の端）に「ページを追加」。左右の矢印キーでもめくる。
- プレゼンテーション: バーと時刻の帯を隠して1ページずつ（縦スクロールのノートも。見開きは見開きのまま）。Apple Pencil はレーザーペンになり（終えると前の道具に戻す）、下に前後のボタン・ページ番号・終了。esc でも終える。
- 解き直し: 線・貼った画像・テキスト・暗記マーカーを隠して、プリント・PDF の背景だけを見せる（`PageCanvasView.hidesOwnWriting`。隠している間はページに触れても何もしない。図形などの道具はやめ、レーザーペンは使える）。上に「解き直し中」と終了。保存しない（開き直すと戻る。今のアプリと同じ）。
- 複製して読む: このノート・ほかのノートを新しいウインドウで開く（iPad の複数ウインドウ。`NotesWindowRouter.openInNewWindow`。同じノートの変更は1つにまとまる）。1つの画面の中で並べるのは下の duet/parity-finish。
- まだ: ハイライトの重ね方（PencilKit のマーカーの描き方は変えられない）。
- 編集画面への手入れは小さく: `relayoutPages` が並べ方の計算を呼ぶ形に（縦スクロールの計算も `PageLayoutMath.vertical` に移した。中身は同じ）、`scrollToPage`・ノート内検索の移動・拡大の下限・見えているページの余裕（横は左右に1画面）・`scrollViewWillEndDragging`・キーボード・`prefersStatusBarHidden`・メニュー2か所。
- テスト `Tests/PageLayoutModeTests.swift`（各めくり方の枠・右とじの並び・止まる枠・保存のキー）。新しいファイルがあるので `xcodegen generate` が要る。

## 覚える・解くの残り（duet/memorize）

- 暗記モードの始め方（`Cards/StickerQuizStart.swift`）: 「暗記マーカーをめくる」で今のアプリの `_startQuiz` と同じシート（続きから・さっきの記録から・すべての付箋・前回×だった付箋だけ）。途中の保存のキーは今のアプリと同じ `quizProgress:<ノート>:all|weak`（weak＝前回×だった付箋＝付箋の `lw`）。前からの「苦手だけめくる」（1回でもまちがえた付箋）は別のキー `:ng` にした。4段階の評価と FSRS は `fsrs.dart`・`srs.dart` と同じ式であることを確かめた（変更なし）。
- 四角の付箋（`Cards/MarkerShape.swift`）: 暗記マーカーのメニューの「形」で「なぞって帯にする／四角で囲む」（端末ごとに覚える）。四角はドラッグの2点から作り、ページの外は切り、画面で10pt未満の辺なら作らない（今のアプリの付箋と同じ）。キャンバスは `PageCanvasView` のなぞりの所に少し足しただけ。
- ノートの単語帳の場所探し（`Cards/VocabularyLocator.swift`）: 単語帳の…「ページで探して追加」で、ノート内検索と同じ文字の配置（PDF の文字・写真と手書きの読み取り・テキストボックス）から語句を探す。まだ読んでいないページは読んでから（画面の上に進み具合）。見つけた所を選ぶと場所（`sourceRect`。余白は今のアプリと同じ）ごと単語帳に入れ、暗記マーカーで隠すか意味を書くかを聞く。長押しの「ページで場所を探す」「暗記マーカーで隠す」も。帯を置くのは `Editor/NoteEditorViewController+Memorize.swift`（元に戻せる）。
- 採点で×だった問題の束（`Cards/GradingMistakes.swift`）: 問題の画面の「×だった n 問を単語帳に入れる」で、教科ごとの束 `grading-<教科>`（`mistakes: true`・部分 `main`）に入れる。表は問題の名前と番号（問題文の Markdown から番号の所を読めればその文）、裏は模範解答・直した答え（無ければ解答の文から）、ポイントは講評・ミス・弱点。次の日から出る。同じ問題は入れ直さない。束はこの端末の単語帳に入る（束の目次は同期しない、AI の束と同じ）。
- キーボードで答える（`Cards/TypedAnswer.swift`）: カードをめくる画面の右上のキーボードの印で入力欄を出す（書く枠とはどちらか一方）。return で答えを見て、打った答えを手書きと同じ `AnswerJudge` で照らす（選択問題は番号でも、全角の数字でも）。打っている間はスペースや数字のキーを文字として通す。
- 勉強の小さな記録（`Cards/StudyLog.swift`・`Sync/StudyLogSyncBridge.swift`）: カードを1枚答えるたびにかかった時間（60秒で頭打ち）をその日・束ごとに足し、kv `cardTime:{yyyyMMdd}:{端末}`（`{date, decks, titles, totalMs, updated}`）で送る。調べた英単語（1〜6語の英語だけ）は kv `lookupWord:{語}`（`{word, context, at, date, count}`）。どちらも送るだけで受け取らないので、kv の受け口の版（`kvHandlersVersion`）は変えていない。調べる入口は、選んだ文の翻訳（`NoteAI.makeTranslation`）と単語帳の「ページで探して追加」。
- 文字の読み取りの言語（`Model/RecognitionLanguage.swift`）: 設定の「書く」に「文字の読み取りの言語」（端末に合わせる・日本語・英語・中国語・韓国語。今のアプリの `documentLanguage` と同じ対応）。`PageTextIndex` が Vision に渡す言語をこれで決める。もう読んだページは読み直さない。定規の単位とサイドバーの位置は duet/tabs-ruler で入れた（下）。
- 長い処理の知らせ（`Platform/ActivityStrip.swift`）: `ActivityCenter.shared.begin("…", progress:)` → `update` → `finish` で、画面の上に文字と細い帯を出す（触れない薄いウインドウなのでシートの上にも出る。長さがわからない間は光が流れる。ドット（黒）では点の列）。今は単語帳のページ探しで使う（取り込み・書き出しでも使うようにした。下の duet/parity-finish）。
- テスト `Tests/MemorizeExtrasTests.swift`。新しいファイルがあるので `xcodegen generate` が要る。

## 問題を解いて提出・録音の要約・小さな秘書の窓・クイックアクション（duet/problems-quick）

- 問題を手書きで解く（`Agenda/AssignmentNotes.swift`）: 問題の画面の「手書きで解く」で、PDF の問題はサーバーから取って PDF のノート（背景が PDF）に、文章の問題は紙のページの絵にして、フォルダ「問題」に作って開く（今のアプリの `AssignmentService.open`）。サーバーの行に `note_id` を書き、未着手なら取り組み中にする。
- 提出（`Agenda/AssignmentEditorBar.swift`）: 問題のノートを開くと上のバーに「提出」。確かめてから各ページを「問題と手書きを重ねた PNG」（長い辺 2400 画素まで）にして `assignments/<id>/submit-<時刻>/pNN.png` に置き、`answer_keys`・`submitted_at` を書いて採点待ちにし、`POST /ai/grade` で採点を頼む。採点待ちは「最新の状態にする／提出し直す」、採点済みは「点数」から結果・解答をノートの最後に加えて見る・×だった問題を単語帳に入れる。自分で採点する問題は「解答を見る」（解答を加えて「解答確認済み」に）。編集画面への手入れはボタン1つ分。
- キーボードで答える: 問題の画面の「キーボードで答える」で `TypedAnswerViewController`（英文和訳・英語の演習・文章の問題を「## 」の見出しで分けたもの。数学・理科・本の PDF・自己採点は出さない。今のアプリの `keyboardSuited`・`splitProblems`）。提出は `content.typed_answers` に書く。
- サーバーの口（`Agenda/AssignmentWork.swift`）: `AgendaRemote.assignmentServer`（同期と同じ PocketBase。`HomeSyncAssignmentServer`）。行の書き換えは「ある行だけ」（消された行を作り直さない）。`device`・`edited` を付ける。テストは `FakeHomeServer`・`FakeAITransport` で。
- 録音の要約（`Recording/RecordingInsights.swift`）: 「要約する」で文字起こし（時刻つき）を家のサーバーの Claude に送る（今のアプリの `summarizeRecording` と同じ頼み方・10分まで）。自動の設定なら文字起こしの後に続けて要約。要約の間に文字起こしし直したら入れない。
- ページの文字の書き起こし（`GlobalSearch/GlobalSearchAIRunner.swift`）: 全体の検索の「文字を読み取る」に「家のサーバーの AI で読み取る」（AI の設定があるとき）。軽いモデルにページの絵を送り、ページの `txt` に書く（同期でほかの端末にも届く）。開いているノートは飛ばす。
- 小さな秘書の窓（`Secretary/SecretaryMiniPanel.swift`）: 本棚の外枠の右下に秘書ボタンを置き（今まで置かれていなかった。設定の「秘書を表示」で隠せる）、押すとボタンの上に幅 340 の窓。今日の声かけ3つ・最近の会話4つ・承認待ち・朝のまとめの気になる所・最後にやったこと（戻す）・ひとこと送る欄・「全部を開く」。
- ホーム画面のクイックアクションと裏での同期（`Platform/AppDelegate.swift`）: `UIApplicationDelegateAdaptor` でつなぐ。項目は最近のノート・新規ノート・スキャン・今日の予定・秘書（ホーム画面は上から4つまでのことがある）。裏での同期は `BGAppRefreshTask`（`com.kokitezuka.printnote.notes.sync`、30分より後に iOS の都合で）が `HomeSyncController.syncNow()` を呼ぶ。Info.plist に `UIBackgroundModes` の `fetch` と `BGTaskSchedulerPermittedIdentifiers` を足した（権限・App Group は足していない）。
- テスト `Tests/AssignmentWorkTests.swift`。新しいファイルがあるので `xcodegen generate` が要る。

## フリーボード・レイヤー・フリーボードのノート（duet/freeboard-layers）

- フリーボード（`Model/PageBoard.swift`）: ページの長押しの「フリーボード」で、四方へ 10〜100% 広げる・無限に広げる。保存は今のアプリと同じ `boardExpansion`（毎回・小数2桁）・`inf`（true の時だけ）・`board`（広がった分 [左, 上, 右, 下]）。範囲と広がり方は `freeboard_layout.dart` と同じ計算（端から幅の 30% に入ると 80% 広げる）。キーの無いページは 0% で読む（今のアプリは 18%）。
- 絵への当て方（`Canvas/PageCanvasView+Board.swift`）: ページの枠はページのまま、広げた所は枠の外に載せる（白地・ページの縁の細い線。`point(inside:)` で触れる所も広げる）。キャンバスは「受け持つ範囲」（`PageBoardLayout.inkRegion`。無限のページは3回分広がる余白を先に持つ）の大きさで置き、`canvasTransform`（範囲の左上だけずらして `inkScale` を掛ける）で画像座標と行き来する。並べ方は `boardSize` で並べてからページの枠を求める。
- 無限フリーボードが広がる（`Editor/PageBoardController.swift`）: 書いて 0.7 秒置いたら確かめ、描いている・打っている間は待つ。広げるのは元に戻すに入れない（今のアプリと同じ）。受け持つ範囲を超えた時だけ、そのページの絵を作り直す（そのページの、それまでの線の元に戻すは続かない）。
- レイヤー（`Model/PageLayers.swift`・`Editor/LayerPanelViewController.swift`）: 今のアプリの5つの層（元ページ・配置画像・手書き・テキスト・付箋と質問）の表示とロックを `layers` の `visible`・`locked` に同じ形で持つ。手書きのレイヤー（足す・消す・並べ替え・名前・表示・ロック・書くレイヤー）はこのアプリで足したもので、`layers` に `ink`（下から上）と `active`、線に `ly` を足す（いちばん下の決まったレイヤー `base` の線には書かないので、レイヤーを使わないノートは形が変わらない）。今のアプリで保存すると `ink`・`active`・`ly` は消え、線は1つのレイヤーに戻る。レイヤーごとに `PKCanvasView` を重ね、書くレイヤーだけ触れる。どのキャンバスもノートの元に戻すを共有する。設定の変更はどれも元に戻せる。
- 描く物: `StudyPage.visibleForRendering`（隠した層・レイヤーを外す）を PDF・PNG・サムネイル・ページの一覧・AI に渡す絵・囲んで質問・検索の読み取りに使う。PDF・PNG・本棚とページの一覧のサムネイルは、広げたページを使った所まで描く（`PageExportArea`）。付箋の切り抜き・AI の絵など、ページの座標のままの絵が要る所は `NoteThumbnailRenderer.draw(usedArea: false)` のまま。
- フリーボードのノート: 新規のメニューの「フリーボード」（`StudyDocument.freeboard`。今のアプリの `_createFreeboard` と同じ 2400×1600 の白紙1枚・まわりに半分ずつ広がった無限フリーボード・題は「フリーボード 月/日」）。
- できないこと: テキストボックスはページの外に新しく置けない。線のあるレイヤーが2つ以上のページでは、投げ縄で選んだ線の色の変更・削除が線には効かない（選んだ線を番号で探すため。テキストなどには効く）。あとで質問の印は付箋・質問の層を隠しても画面からは消えない（書き出しには出ない）。
- テスト `Tests/PageBoardTests.swift`・`Tests/PageLayersTests.swift`。新しいファイルがあるので `xcodegen generate` が要る。
## ノートのタブ・定規・描いて止めて直した図形のつまみ・サイドバーの位置（duet/tabs-ruler）

- ノートのタブ（`Windows/NoteTabs.swift`・`Editor/NoteTabStrip.swift`）: 編集画面のナビゲーションバーのすぐ下に細い帯（`additionalSafeAreaInsets` でその分下げる）。今のアプリの `note_tab_bar.dart` と同じく2つ以上の時だけ・最大12個（開いたノート以外の古いほうから外す）。タップで本棚に戻らずナビゲーションの中の編集画面を入れ替え（ロックは `NoteLockFlow`）、×で閉じる（開いているノートなら残りの右端へ、無ければ本棚へ）、ドラッグで並べ替え（画面の端へ運ぶと新しいウインドウ）、長押しで「新しいウインドウで開く」「他のタブを閉じる」「閉じる」。並び（`NoteTabList`）はウインドウ（シーンの `persistentIdentifier`）ごとに UserDefaults の `notes.openTabs.v1` へ（16ウインドウまで）。狭い画面・プレゼンテーション中は出さない。設定「書く › ノートのタブ」（`notes.tabs.visible`）。編集画面への手入れは3行の呼び出しだけ。
- 定規（`EditorTools/RulerTools.swift`・`EditorTools/RulerOverlay.swift`）: 定規のボタンの長押し（と定規そのものの長押し）で、目盛りつきの定規・三角定規（45°、30°/60°）・分度器・Apple の定規と、単位を選ぶ。定規は編集画面の上（スクロールの外）に置き、定規の上の指だけを受ける（1本で動かす・2本で回す・15°ごとに吸い付いて手ごたえ・ダブルタップで水平）。ペンで辺に沿って描くと、描き終えた線を辺（分度器の丸い辺なら弧）へ線の太さの半分だけ外に沿わせて置き換え（元に戻せる「定規に沿わせる」）、長さを少し出す。目盛り・長さはいちばん見えているページの短い辺を A4 の 210mm とみなす（今のアプリと同じ）。単位は cm・mm・インチ（設定「書く › 定規の単位」、`notes.ruler.unit`）。沿わせるのは `InkGestures.swift` の `strokeFinished` の最初から呼ぶ（PageCanvasView は触っていない）。
- 描いて止めて直した図形のつまみ（`EditorTools/SnappedShapeEditing.swift`）: `StrokeSnapper` が図形に直して置いた直後に、図形の道具と同じ形のつまみ（角・両端で大きさ、上で動かす、右で回す）。ペンシルでも指でもつかめ、外に描き始めると消える。PencilKit の線を差し替える（インク・作った時刻はそのまま、元に戻せる「図形の変更」）。四角・円・三角・座標軸は回すと多角形（座標軸は曲線）の形で保存する。
- サイドバーの位置（`Library/LibrarySplitViewController.swift` の `LibrarySidebarSettings`）: 設定「外観 › サイドバーの位置」で左右（`UISplitViewController.primaryEdge`、開いているウインドウにもすぐ当てる）。
- テスト `Tests/TabsRulerTests.swift`（タブの並び・ウインドウごとの保存・目盛りと単位・角度の吸い付き・辺と弧に沿わせる・図形のつまみの動かし方）。新しいファイルがあるので `xcodegen generate` が要る。

## 自宅サーバーの組み込みの値（`Settings/HomeServerDefaults.swift`・`scripts/make-home-defaults.py`）

- 今のアプリの `home_server_secrets.dart`（git に入れない）と同じ働き。サーバーのアドレス・ほかのアドレス・AI の合言葉・同期の合言葉・ルート証明書を、git に入れない `NotesApp/Resources/HomeServerDefaults.plist` に置き、アプリに入れる。設定で入れた値が空の欄だけこの値を使う（入れた値が勝つ。欄を空にすると組み込みの値に戻る）。ファイルが無ければ今までどおり空。
- Mac での準備（1回だけ。値が変わったらやり直す）:
  1. `study_app/lib/data/home_server_secrets.dart` が Mac にあることを確かめる（今のアプリを組み立てていれば有る）。
  2. リポジトリのいちばん上で `python3 native_notes/scripts/make-home-defaults.py`。Dart の定数（`homeServerDefaultUrl`・`homeServerUrls`・`homeServerDefaultAiToken`・`homeServerSyncKey`・`homeServerRootCertificate`。複数行の `r'''…'''` も読む）を読んで plist を書く。値は出さず「あり／なし」と件数だけ出す。Dart のファイルが無ければ何も書かずに止まる。書き先が git で無視されていなければ書かない。
  3. `cd native_notes && xcodegen generate`（`NotesApp` の下のファイルはあるものだけ取り込むので、plist を作ったあとに作り直す）。そのあと組み立てる。
- ひな形 `scripts/HomeServerDefaults.example.plist`（値は空。`NotesApp` の外なのでアプリには入らない）。キー: `baseURL`・`alternateURLs`（文字の配列）・`aiToken`・`syncKey`・`rootCertificatePEM`。手で作るときはこれを `NotesApp/Resources/HomeServerDefaults.plist` に写して埋める。
- 当てはめる所: AI（`AISettingsStore.load`。アドレスは今のアプリの `_bases` と同じく、入れたアドレスが組み込みの一覧にあれば一覧のほかのアドレスも試し、最後につながったものを先に。3つ目からは `AIServerSettings.extraURLs`）、同期（`HomeSyncController.effectiveConfig`・`syncKey`）、朝の音声・Podcast（`NotifyServerSettings.load`）、「つなぐ先」の確かめと「足りないもの」。ルート証明書は今のアプリと同じく、組み込みの証明書と貼り付けた証明書の両方を使う。秘書も使う（今のアプリの秘書は同期と同じサーバー・合言葉なので）。
- 設定の画面（`AISettingsViewController`・`HomeSyncSettingsViewController`・`HomeServerSettingsViewController`・「つなぐ先」）には保存した値だけを出し、空の欄は「組み込みの値を使っています」（詳細は「組み込み」）とだけ書く。合言葉は見せない。保存した値だけを読む `AISettingsStore.loadStored`・`NotifyServerSettings.loadStored`・`HomeSyncController.savedSyncKey` を足した（組み込みの値を保存に書き込まないため）。
- テスト `Tests/HomeServerDefaultsTests.swift`（組み込みの値は差し込む。本物の plist は読まない）。組み込みの値がある Mac でも結果が変わらないよう、`NoteAITests` は `builtIn: .empty` を渡す。新しいファイルがあるので `xcodegen generate` が要る。

## AI・自宅サーバーへのつなぎ方を1つに（`Settings/HomeServerConnection.swift`、duet/ai-wiring）

- 今のアプリは、AI・Podcast・予定づくり・採点・秘書・朝の音声のどれもが、同じ1つの設定と同じ `HomeServerClient`（ルート証明書でも確かめる・家の LAN と VPN を順に試す）を使う。Swift 版も同じにした。
- 値の決め方 `HomeServerSettingsResolver`: その機能の保存した値 → つなぐ先の共通の設定（一度でも保存したときだけ）→ 同じサーバー（アドレスが重なるか、アドレスの無い欄）のほかの機能の値 → 組み込みの値。だから「AIの設定」だけを入れれば、AI の機能・AI で学ぶ・目次・予定づくり・採点・Podcast・朝の音声（同期の合言葉があれば）・秘書（同期と同じサーバーと合言葉）がつながる。純粋な部分は `HomeServerResolution.resolve`。
- 通信 `HomeServerSession`（証明書ごとに1つの URLSession。確かめ方は `HomeServerTrust`＝AIClient の送り口と同じ）と `HomeServerFallback.run`（つながらない・時間切れのときだけ次のアドレスへ。証明書の失敗では試さない。最後につながったアドレスは全部の機能で1つ `HomeServerAddresses.lastWorking`）。
- 使う所: `AISettingsStore.load`（AIClient を使う全部）、`HomeServerAIStudyTransport`（`AIClient.send` に乗せた）、`NotifyHomeServerClient`（Podcast・朝の音声・秘書の音声）、`HomeKVSecretaryTransport`（`SecretaryConnectionSettings.makeTransport`）、`ConnectionChecker`（秘書・朝の音声の確かめも証明書と2つのアドレスで）。予定づくり・採点の AI は `URLSessionAITransport.shared` を使う。ヘッダーは今のアプリと同じ（AI は `Authorization: Bearer`、PocketBase・kv は `X-Printnote-Key`）。
- エージェントの「未設定」は、使うたびに `AISettingsStore.load` を読む（`HomeServerAgentModel`）。AI の設定を保存すると `AISettingsStore.didChange` で表示が変わる。
- エージェントから解説役・編集役を呼ぶ命令 `Agent/AgentAIRoleTools.swift`: `explain_page`（読むだけ。`NoteAIChatService` で1ページを解説）、`rewrite_page`（変更。`NoteAIEditor` で1ページを直す。権限のモードに従って確かめ、ページの文字・付箋・アウトラインの控えを取るので履歴から戻せる。AI に頼むのは「実行」のあと。ページの増減・カード・問題・ノート名・マーカーは入れない）。
- テスト `Tests/HomeServerConnectionTests.swift`。新しいファイルがあるので `xcodegen generate` が要る。

## 前の開発の失敗から直した細かい所（duet/polish-lessons、`docs/LESSONS.md`）

- `docs/LESSONS.md` … Flutter 版と Swift 版の直しの記録・本人の声からまとめた失敗の一覧と、Swift 版でどこが避けているか。
- 同期の知らせでノートを読み直す時、書きかけの文字を先に確定し、まだ書いていない変更があれば読み直さずに先に書いて送る（同期が混ぜた結果をもう一度知らせる）。ペンが触れている間は読み直さない（`NoteEditorViewController.reloadAfterOutsideChange`）。
- `Editor/LastPageMemory.swift` … 最後に見ていたページ（id）を端末に覚え、次に開いた時そこから始める。検索などが頼んだページ（1ページ目も）が先。ノートを最後に開いた時刻（`NoteOpenedMemory`。ホームの「最近開いたノート」）もここ。
- `EditorTools/UndoFeedback.swift` … 2本指・3本指のタップで元に戻した・やり直した時、何を戻したかを上に一瞬出し、軽い触覚。
- `Platform/FileErrorText.swift` … ファイル・作成・書き出し・読み込みの失敗を、生の英語ではなく「何が起きたか＋次の手」の日本語1文に。
- 一覧の絵を幅 720 画素（前は 480）、ページ一覧を 540 画素（前は 360）に。覚える量は大きさ（96MB）で決める。名前を変えるとウインドウの名前も替わる。
- テスト `Tests/PolishLessonsTests.swift`。新しいファイルがあるので `xcodegen generate` が要る。

## ボタンの並べ方を優先度で整理（`docs/DESIGN-RULES.md`、duet/button-priority）

- `docs/DESIGN-RULES.md` … Apple HIG と UI UX Pro Max からまとめた、ボタン・メニューの置き方の決まり（左・真ん中・右、よく使う順、区切りは3つまで、消す操作は最後、44pt、同じ操作は同じ名前と記号）。
- 編集画面（iPad）の真ん中: 書く道具 ／ 覚える道具（暗記マーカー・見せる隠す・疑問）を別のまとまりに（`EditorToolbarItemID.role`・`EditorToolbarLayout.groups`）。保存した並びはそのまま使い、混ぜて並べた時は1つのまとまり。`customizationIdentifier` は v3。
- ＋: 画像・書類 ／ 道具（定規・図形…）／ 貼り付け。ページの長押し: 移動 ／ このページ ／ 表示。AI の長押し: 聞く ／ 頼む・作る ／ 履歴と「つなぐ先」（前の「AIの設定」）。「⋯」: 録音と Podcast を「音声」に。
- ライブラリ: ボタンの並びは今のアプリのまま。「⋯」の中を 探す ／ ここで ／ アプリ に。ページ一覧の選択中は「削除」を「複製」から離す。囲んで質問の右上は「つなぐ先」の記号。
- テスト `Tests/ButtonPriorityTests.swift`。新しいファイルがあるので `xcodegen generate` が要る。

## iPadOS の標準アプリと同じ動きに（duet/natural-feel、`docs/DESIGN-RULES.md` の 6）

- `Platform/UnsavedChangesGuard.swift` … 書きかけのあるシートを下へなぞって（iPad では外をタップして）閉じようとすると、シートが戻って「変更を破棄」「編集を続ける」を出す（メモ・リマインダーと同じ）。書きかけが無ければそのまま閉じる。単語の追加・編集、目標、授業でわからなかったこと、次のテストの範囲に付けた。純粋な比べ方は `UnsavedChanges.differs`。
- ライブラリ: ⌘A（メニューの「すべてを選択」）で選ぶ状態にして全部選ぶ。選ぶ間は esc でやめる・⌘⌫ でゴミ箱へ（⌘ の長押しの一覧にも出る）。家のサーバーと同期している時は、下へ引くと今すぐ送受信（ゴミ箱では出さない）。長押しで持ち上げるのはノートの紙（ドットではタイル）の形だけ。
- ページ一覧: 2本指でなぞると選ぶ状態になって続けて選べる。長押しで持ち上げるのはページの紙だけ。
- 指で描くの「自動」は、iPad ではシステムの設定「Apple Pencil だけで描く」に従う（Pencil をつないだことが無い・その設定を切った iPad は指で描く）。iPhone・Mac は今までどおり。
- 小さな直し: 秘書の画面でキーボードが出る時に上の知らせの欄が跳ばずに縮む。AI の4択・フラッシュカードの ← → に名前（⌘ の一覧に出る）。予定の「学校からの連絡」の吹き出しを押した行から出す。
- テスト `Tests/NaturalInteractionTests.swift`。新しいファイルがあるので `xcodegen generate` が要る。
## 書き込みを PDF の注釈として残す・取り込む（GoodNotes・ほかの iPad との行き来）
- 書き出しの設定（`Library/NoteExportOptionsViewController.swift`）に「書き込みを注釈として残す（ほかのアプリで消せる）」を足した（PDF の時だけ。既定は OFF＝今までどおり焼き込み。選んだ値は覚える）。ON の時は `PDF/NotePDFAnnotationExporter.swift` で書き出す:
  1. PDF から作ったページは、元の PDF のページを画像にせずそのまま描く（文字も選べるベクターのまま。`NotePDFVectorPages`）。白紙・写真・テンプレートのページは今までどおり背景の画像。貼った画像・暗記マーカー・回したテキストボックスはページの中身として描く。
  2. できた PDF を PDFKit で開き、線を1本ずつ ink 注釈、テキストボックスを freeText 注釈（ヒラギノ角ゴ）として足す。
- 読み込み: 「読み込む」で PDF を選ぶと、線・テキストにできる注釈（ink・freeText・塗りの無い square・circle・line）があれば「書き込みを線として取り込む／背景のまま取り込む」を聞く（`Import/PDFAnnotationImportPrompt.swift`）。線として取り込むと、注釈をノートの線（色・太さ・蛍光ペン）とテキストボックスにし、取り出した注釈を除いた PDF を背景にする（二重に見えない）。リンク・フォーム・付箋のメモなど、ほかの注釈は背景の一部のまま。
- 座標（`PDF/NotePDFAnnotations.swift` の `NotePDFCoordinates`）: PDF のページの座標（点・y が上向き）と、ノートの画像座標（150dpi・左上が原点）を、cropBox と /Rotate（90 度ずつ）を入れて行き来する。広げたページ（ボード）は書き出す範囲の左上を origin にする。ink 注釈の点は「注釈の枠の左下から」で渡し、読む時は枠に収まる方（枠から／ページから）を選ぶ。
- 筆圧: PDF の ink 注釈は1本1つの太さなので、線の基本の太さで一定にする。蛍光ペンは濃さを 0.4 倍にした ink 注釈で書き、0.75 より薄い ink 注釈は蛍光ペンとして読む。
- 別の iPad のこのアプリへ: 書き出した PDF を AirDrop などで送り、「読み込む」で選んで「書き込みを線として取り込む」。手書きは消しゴムで消せる（元データの zip で送れば、筆圧も含めてそのまま）。
- GoodNotes へ: 「注釈として残す」で書き出した PDF を GoodNotes で読み込む（ファイルから読み込み・共有シートの「GoodNotes で開く」）。注釈は GoodNotes の消しゴムで消せる（GoodNotes の版によっては背景に焼き込まれることがある）。
- GoodNotes から: GoodNotes の書き出しで PDF を選び、注釈（手書き）を編集できる形で書き出す設定にする（版によって「編集可能な注釈」「Editable annotations」などの名前。焼き込む設定だと線は取り出せず、背景のまま）。その PDF をこのアプリで読み込み、「書き込みを線として取り込む」。`.goodnotes` の形は公開されていないので読まない。
- 気をつけること: ほかのアプリでは見た目が少し違うことがある（線の太さが一定・ペンの質感が無い・freeText の文字の組み方）。注釈は PDF の中身より前に出るので、線が貼った画像の上に来ることがある。書き出した PDF はファイルアプリのマークアップで開け、注釈を消しゴムで消せる。元の PDF のリンク・フォームは、ページの中身として描くので押せなくなる。
- 試験: `Tests/PDFAnnotationTests.swift`（座標の回転・注釈の形・書き出し → 取り込みで同じ線とテキスト・回したページ・ベクターのページの描き方）。
- 新しいファイル: `PDF/NotePDFAnnotations.swift`・`PDF/NotePDFAnnotationExporter.swift`・`Import/PDFAnnotationImportPrompt.swift`・`Tests/PDFAnnotationTests.swift`。`xcodegen generate` が要る。
## ホームを今のアプリの並びに戻す（duet/home-old-layout、`docs/OLD-HOME-LAYOUT.md`）
- 最初の画面（本棚の「すべて」）の上を、今のアプリ（Flutter の library_screen.dart）と同じ並びにした。ほかの画面は今の Swift の見た目（ドット・標準）のまま。
- 上から: 予定への影響の知らせ（閉じる・予定を作り直す）→ 今日の一言 →「今日」の面（今日・日付 ｜ 予定を開く ›、数字の帯（今日の予定・暗記マーカー・カード・問題）、次にやる予定3行）と目標の面（幅があれば横並び、狭ければ縦積み）→ フォルダ → ノート。iPhone は 今日のタスク → 復習（カード・暗記マーカー・問題）→ 目標。決まりは `Library/HomeLayout.swift`（窓 600 未満で iPhone の並び、1100 未満で 2×2、一覧 760 以上で横並び）、絵は `Library/TodayDashboardView.swift`、つなぎは `List/NotesListViewController+Today.swift`。
- サイドバーの「学習」を今のアプリの順（今日の予定・秘書・問題・カード・受講予定表・今朝の音声、その後に今日の復習・苦手・エージェント）にし、残りの予定・秘書の知らせ・未提出・今日のカードの数を強調の色で出す。
- iPhone・Slide Over でも最初の画面をホームにした（サイドバーの一覧は左上の戻るボタンから）。ノートもフォルダも無い時は「最初のノートを作成」と［新しいノート］。「今日」の欄を閉じる印は外した（「⋯」で隠すのは残す）。
- 新しいファイル: `Library/HomeLayout.swift`・`Tests/HomeLayoutTests.swift`・`docs/OLD-HOME-LAYOUT.md`。`xcodegen generate` が要る。

## ホームの「今からやること」「最近開いたノート」（duet/home-now-recent。Swift だけ、本人の頼み）
- ホームのいちばん上（予定への影響の知らせの下、今日の一言・「今日」の欄の上）に2つの欄を足した。iPhone も同じ順（今からやること → 最近開いたノート → 今日の一言 → 今日のタスク …）。ノートもフォルダも無い時・探している時は出さない。どちらも「⋯」の「「今からやること」を表示」「「最近開いたノート」を表示」で隠せる（`HomeSectionPreference`。3つとも隠すと欄ごと出さない）。
- 今からやること: 今ある値から今すぐやる 1〜3 件（`HomeNow.select`）。順は 今の時間帯・60分以内に始まる予定 → 遅れ（時間帯の終わり・取り組む日が過ぎた予定と問題）→ 今日の分（時刻の無い予定の次の項目・今日取り組む問題）→ 今日の予定の先の項目 → 今日の復習（暗記マーカー・カード）→ 授業でわからなかったこと。予定の項目は2つまで、予定に付いた問題・わからなかったことは二重に出さない。予定の項目は左の丸で済みに、右のボタン（開く・解く・復習・見直す）か行で、付いたノート・問題・学習マネージャーのその時間帯・今日の復習・記録したノートのページを開く。予定の置き場が無くやることも無い時は欄ごと出さない。
- 最近開いたノート: 開いた時刻の新しい順に10冊まで横に流す（`HomeRecent.select`。記録の無いノートは更新日で補う。ゴミ箱は出さない）。表紙は `NoteThumbnailRenderer`、押すと前に見ていたページから開き（`LastPageMemory`）、長押し・右クリックで本棚と同じメニュー（`LibraryActions.noteMenu`）。ロックしたノートは絵を出さず鍵の印だけ（開く時は Face ID など）。
- 開いた時刻は `Editor/LastPageMemory.swift` の `NoteOpenedMemory`（UserDefaults `notes.openedAt`、新しい60冊まで）。`LibrarySplitViewController` がノートの画面を出した時に覚える。
- 選び方・文は `Library/HomeLayout.swift`（`HomeNow`・`HomeRecent`・`HomeTop`・`HomeText.relative`）、絵は `Library/TodayDashboardView.swift`（`HomeRecentNoteCardView`）、つなぎは `List/NotesListViewController+Today.swift`。試験は `Tests/HomeLayoutTests.swift` の `HomeNowRecentTests`。新しいファイルは無い。

## 時間割に合わせて授業のノートを前に出す（duet/timetable-notes。Swift だけ、本人の頼み。`docs/OLD-HOME-LAYOUT.md` の 7）
- 授業中はその授業の、休み時間・1時間目の前は次の授業のノートを、ホームの「今からやること」のいちばん上（「次の授業」「授業中」の1行。上限3件の外）と「最近開いたノート」の先頭（表紙に札、見出しに「3限 数学Ⅱ の前」）に出す。前に出すのは4冊まで。最後の授業の後・日曜・時間割の無い曜日・合うノートが無い時は今までどおり。
- 時間割の元: アプリには授業の時間割のデータが無かった（「受講予定表」はスタディサプリの講座、家のサーバーの予定 `/ai/agenda` は勉強の項目で授業の時刻・教科は来ない）。そこで、本棚の「⋯」›「時間割と授業のノート…」で1週の時間割（月〜土の教科・コマの時刻）を入れてもらう。「カレンダーの授業も使う」を入れると、その日のカレンダー（端末に入れた Google カレンダーなど）の授業の予定（題名が教科名、20〜150分）があればそちらを使う（時間割の変更のため。読むだけ。許可は入れた時にだけ求める）。
- ノートとの合わせ方（確かな順）: 自分で決めた「教科ごとに使うノート」（ノート・フォルダ。あればそれだけ）→ ノートの教科 → フォルダの名前 → 題名 → その教科の授業の時間（10分前から）に2回以上開いた記録。教科名のゆれは小さな言い換えの表でそろえる（数学Ⅱ・数II・数学2、英語コミュニケーション・英コミュ、世界史探究・世界史 など。段の無い「数学」は「数学Ⅱ」に弱く合う）。
- 次の授業を出す時: 「休み時間はいつも」（既定。1時間目の前は60分前から）・15分前から・30分前から・60分前から。
- 本棚が見えている間は、分の変わり目ごとに上の2つの欄を見直し、変わった時だけ描き直す（「今」「まもなく」が古くならない）。
- 選び方は `Library/HomeLayout.swift`（`SubjectName`・`WeeklyTimetable`・`ClassTimetableResolver`・`HomeClassClock`・`HomeClassBoost`・`HomeClassPick`）、設定・開いた記録・カレンダーは `Library/ClassTimetableStore.swift`（`HomeClassPreference`・`NoteOpenLog`・`ClassCalendarSource`・`HomeClassCollector`）、設定の画面は `Library/ClassNotesSettingsViewController.swift`。開いた1回ずつの記録 `NoteOpenLog`（UserDefaults `notes.openLog`、300件）は `NoteOpenedMemory.record` が一緒に書く。試験は `Tests/HomeClassNotesTests.swift`。新しいファイルがあるので `xcodegen generate` が要る（`NSCalendarsFullAccessUsageDescription` も足した）。

## 学びのたねと合わせる（duet/manabi-sync、`docs/MANABI-SYNC.md`）

- 親はノートアプリ。ノートで作った束（`chat-`・`vocab-`・`grading-`、source が chat / note / grading / manabi）はカード id ごとに合わせる（重ならない・両方で変わったら `edited` の新しいほう・同じならノート・消したものは前にそろえた指紋で見分ける）。本の束は今までどおり届いた形のまま。
- `Cards/ManabiSync.swift`: 暗号化されたファイルの見分け（解かずに飛ばす）、合わせ方（`ManabiCardMerge`）、学びのたねの書き出しの読み込み（`ManabiImport`。decks.js・束の JSON・`{decks, progress}` のまとめ。覚え具合も入れる）。単語帳の読み込み（`DeckFileImport`）はこれを使う。
- `Sync/ManabiSyncBridge.swift`: 設定 `manabi.sync.enabled`（既定オフ。単語帳の右上「学びのたね」メニュー）。オンのときだけ、ノートの束を家のサーバーの `decks`・`deck:{束}:{部分}` と合わせて送り、受け取るときも置き換えずに合わせる。基準は同期の状態フォルダの `manabi-sync.json`。`CardSyncBridge.deckInterceptor`・`HomeSyncController` から呼ぶ。
- 学びのたねのリポジトリ・サーバーには書かない。暗号は解かない。決めてほしいことは `docs/MANABI-SYNC.md` の 7。
- テスト `Tests/ManabiSyncTests.swift`。新しいファイルがあるので `xcodegen generate` が要る。
- 学びのたね用の書き出し（duet/manabi-export）: 単語帳の右上「学びのたね」メニュー › 「学びのたね用に書き出す」。「ノートで作ったカードだけ」（既定）か「すべてのカード」を選ぶと、`{format, version, exportedAt, scope, decks, progress}` の1つの JSON（`manabi-cards-YYYYMMDD.json`、暗号にしない）を作って共有シート（Mac は書き出しの画面）へ渡す。選ぶ画面で「公開の場所には置かない」と出す。形は `docs/MANABI-SYNC.md` の 6b（読み込みと同じ形なので、そのまま読み込み直せる）。作るのは `Cards/ManabiExport.swift`、テスト `Tests/ManabiExportTests.swift`。新しいファイルがあるので `xcodegen generate` が要る。

## ホームからワンタップで今日の復習（duet/review-now。Swift だけ、本人の頼み。`docs/OLD-HOME-LAYOUT.md` の 6b）
- ホームのいちばん上に「今日の復習 12件 ［▶ 始める］」の枠（ドット・標準とも）。押すと今日の復習（期限の来た暗記マーカー → カード。中身は今までの `TodayReview`）の最初の段をすぐ始める。今日の分が無い日は「今日の復習は終わり」（押せない、高さは同じ）。
- 始め方は `Cards/TodayReviewStart.swift`（`TodayReviewStart.firstStep`・`TodayReviewLauncher`・枠の字は `TodayDashboard` の拡張）。`TodayReviewViewController.prepareFirstStep` が裏で読んで最初の段の画面を作り、今日の復習の画面とまとめて積む。
- 同じ始め方を、機能を探す・今からやることの「復習」・毎日の復習の通知（目印 `review`）・クイックアクション「今日の復習」・ショートカット `StartTodayReviewIntent`（Siri「（アプリ名）で今日の復習を始める」）・メニューの ⌘R から使う。
- 1分ごとの見直しで今日の復習の数も見直す（日付が変わった・ほかの端末でめくった）。試験は `Tests/TodayReviewStartTests.swift`。新しいファイルがあるので `xcodegen generate` が要る。

## 同期を GoodNotes のように落ち着かせる（duet/sync-live）
- 届いた変更をその場で当てる: `Sync/RemoteDocumentDiff.swift`（画面の版と届いた版の違い `RemoteDocumentDiff`、元に戻す履歴から外すものを決める `RemoteUndoPolicy`、目印 `RemoteUndoTracker`）。編集画面の `applyOutsideChange` が、画像・付箋・テキストだけ変わったページは今の絵に差し替え、線・大きさが変わったページだけ作り直す。元に戻す履歴は、ぶつかる操作だけ外す（部品の操作は「ページ × 種類」の目印を target にして入れる）。
- ノートのファイルの共通の鍵と読んだ中身の覚え: `Sync/NoteFileCoordinator.swift`（`DocumentStore` と `FileHomeSyncLocal` が使う）。
- 変わったらすぐ受け取る: `Sync/HomeRealtime.swift`（SSE の読み方 `SSEParser`、PocketBase の知らせ `HomeRealtimeMessage`、購読 `HomeRealtimeTopics`、つなぎ続ける `HomeRealtimeClient`）。`URLSessionHomeTransport.eventStream` で SSE をつなぐ。設定 `homeSync.realtime`（既定オフ。同期の設定の「すぐに受け取る」）。つながっている間、同期エンジンの見回りは 30秒（変化の直後）・2分。
- 墓石を捨てるのは、最後に受信が最後までうまくいったのが60日以内で、そのノートに送っていない変更が無い時だけ（`DocCRDT.gcBefore(now:lastSuccessfulPull:hasUnsentChanges:)`、覚え書き `lastPullOkMs`）。送る時の混ぜ合わせでは捨てない。
- 試験は `Tests/SyncLiveTests.swift`。新しいファイルがあるので `xcodegen generate` が要る。サーバーは変えていない。

## 前のアプリとの差の残り（duet/parity-finish）

- 編集画面の「書き出す」（`Editor/EditorExportMenu.swift`）: 題名のメニュー（名前の変更・履歴・ロックと同じまとまり）に「書き出す › PDFで書き出す／書き出しの設定…／元データ（zip）で書き出す」。本棚の長押しと同じ `NoteExportCoordinator` を使い、書き出しの設定は今見ているページを「このページ」として選べる。区切りは増やしていない。
- 複製して読む（`Editor/ReadAlongPane.swift`、入口は `Editor/PageModeController.swift`）: iPad の広い画面では「このノートを右に並べる（同じページから）／ほかのノートを右に並べる…」で、編集画面の右半分にもう1つの編集画面（書ける。狭い画面と同じ道具の並び）を開く。左のページは左半分に並べ直す（`scrollView` の右端を右半分の左端にするだけ）。右半分の上の ✕・メニューの「並べて読むのを閉じる」・プレゼンテーションを始めた時・画面が狭くなった時に閉じる。狭い画面では新しいウインドウ、それも使えない iPhone では全画面でもう1つ開く（✕ で閉じる）。どれを出すかは `ReadAlongPlan`。同じノートの変更は `OpenNoteRegistry` で1つにまとまる（ほかのウインドウで開いた時と同じく、もう一方が書くと読み直す）。
- 長い処理の知らせ（`Platform/ActivityStrip.swift`）を増やした: PDF・ノートの読み込み（`Import/NoteFileImporter.swift`）・スキャンの取り込み（何枚目。`Import/DocumentScanner.swift`）・共有やドラッグで来たファイル（何個目。`Notify/SharedContentImporter.swift`）・PDF/PNG と元データの zip の書き出し（何冊目・何%）。zip の読み込みは前から。書き出しの確かめの表示に「裏で続ける」を足し、閉じても帯に進み具合を残して書き続け、できたら共有シートを出す（その間に画面を閉じても、始めたウインドウで渡す）。帯の文字は `ExportActivityText`・`ImportActivityText`。
- 編集画面への手入れは小さく: `noteExporter`（1行）・題名のメニューに1行・`commitPendingEdits` で右半分の分も確定・ページ番号の表示を `scrollView` の真ん中に。
- テスト `Tests/ParityFinishTests.swift`。新しいファイルがあるので `xcodegen generate` が要る。

## 署名が要るもの（共有シート・ウィジェット・コントロールセンターの「スキャン」）

3つとも App Group（`group.com.kokitezuka.printnote`）でアプリと受け渡すので、Apple ID の署名が要る。普段の組み立て（`project.yml`）には入れていない。コードはできている:

- 共有シートの「ノートに送る」: `ShareExtension/`（送り先に最近のノートを選べる。一覧はアプリが App Group に書く `Notify/SharedRecentNotes.swift`）
- ウィジェット（最近のノート・すぐ始める。ホーム画面とロック画面）とコントロールセンターの「スキャン」: `WidgetExtension/`
- ウィジェット「今日の進み具合」（小・中・大）: 今日の予定の済んだ数・残り時間・次にやること・まとまりごとの棒と、今週の受講の講座ごとの棒。アプリが予定や受講が変わるたびに App Group の `study-progress.json` に書き（`Agenda/StudyProgressPublisher.swift`・`Notify/SharedStudyProgress.swift`）、`WidgetCenter` で描き直してもらう。ウィジェットは読むだけで通信しない（`WidgetExtension/StudyProgressWidget.swift`）
- 押した時に開くリンク: `printnote://open?note=…`・`printnote://scan`・`printnote://new`・`printnote://review`・`printnote://agenda`（学習マネージャー）・`printnote://sapuri`（受講予定表）

Mac での手順:

1. Xcode › 設定 › アカウント で Apple ID を足す（無料の Apple ID でもよい。チームはいつもの `WKQ5X9RU93` か、自分の個人チーム）。
2. `native_notes` で `xcodegen generate --spec project-widgets.yml`（ウィジェットだけ。共有シートは `project-share.yml`）。
3. Xcode で PrintNoteNotes・PrintNoteWidgets（共有シートなら PrintNoteShare も）の target の「Signing & Capabilities」で Team を選び、App Groups に `group.com.kokitezuka.printnote` が付いているのを確かめる（無ければ ＋ で足す）。
4. いつもどおり PrintNoteNotes を iPad に入れる。ウィジェットはホーム画面の長押し › 編集 › ウィジェットを追加 › プリントノート、スキャンはコントロールセンターの編集 › コントロールを追加 から。

無料の Apple ID の署名は7日で切れる（切れたら入れ直す）。前のアプリ（Flutter）も同じ App Group なので、両方入っていると共有シートで送ったものは先に開いた方が取り込む。
