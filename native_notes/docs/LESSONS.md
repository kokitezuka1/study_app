# 前の開発の失敗から（2026-12-13）

Flutter 版（`ref-old-work` の study_app/lib 163 コミット・docs/*.md）と、Swift 版の直しの記録・本人の声から、
くり返し起きた失敗をまとめた。Swift 版で「もう避けている（どこで）」「今回直した」「まだ」を書く。

## 書いたものが消える・戻る（いちばん大事）
- 受信で、入力中の文字・書いたばかりの線が消えた（Flutter 868e37a・overhaul 段1）。
  → 今回直した: 同期の知らせで読み直す前に書きかけを確定し、まだ書いていない変更があれば先に書いて送る。
    ペンが触れている間は読み直さない（Editor/NoteEditorViewController.swift `reloadAfterOutsideChange`）。
- 消した線が戻る・書いた線が消える同期（sync-crdt-spec）。
  → 済み: 部品ごとの版と墓石（Sync/DocCRDT.swift・Sync/HomeSyncEngine.swift）。
- 裏へ回す・閉じると書きかけが残らない（overhaul 段1-2）。
  → 済み: ウインドウが裏へ回る時に確定して書き切る（PrintNoteNotesApp.swift・Library/LibrarySplitViewController.swift）。
- 描いた線が、開き直す・スクロールで戻る・同期すると一定の太さの線に変わる（筆圧の太さ・鉛筆の濃さ・傾きが消える）。
  部分消しで消した所が、開き直すと戻る（PencilKit の mask を保存していなかった）。
  → 今回直した: 点ごとの太さ（width に対する割合）・濃さ・向き・傾き・時刻を保存し、部分消しの線は残った範囲ごとに分けて保存する
    （Canvas/InkBridge.swift・Model/InkModel.swift・docs/INK-FORMAT.md）。投げ縄で動かした・色を変えた線は id を保つ。
- 2つのウインドウで同じノートを書くと片方が消える。
  → 済み: Windows/OpenNoteRegistry.swift。
- ページの操作の取り消しが、後で書いた会話・目次まで戻す（6baa7cd）。
  → 済み: Editor/ExtraUndoPatch.swift。
- 名前の変更で更新日時が動く・古い内容で上書き（4dbd2d5）。
  → 済み: Model/DocumentStore.swift `rename`（待っている版に当てる）。

## 手のひら・ジェスチャーのぶつかり
- 手のひらで2本指タップの取り消しが走る（overhaul 段1-4）。
  → 済み: Pencil の直後1秒は無視（EditorTools/EditorShortcuts.swift `FingerTapPolicy`）。
- 指のタップの取り消しが目に見えず、勝手に戻っても気づけない。
  → 今回直した: 何を戻したかを上に一瞬出し、軽い触覚（EditorTools/UndoFeedback.swift）。
- ノートの上の横ドラッグで一覧へ戻ってしまう（6d9bfb8）。
  → 済み: 編集画面では画面全体の戻るジェスチャーを止め、左端の指スワイプだけ残す。
- Pencil を浮かせている間の指スクロールが捨てられる（60fcf90）。
  → 済み: PencilKit に任せ、スクロールは指だけ（configureScrollView）。

## 重い・ぼやける
- ノートを開くと固まる・消しゴムがカクつく（a6d81ae・41ad265・c962a43）。
  → 済み: 見えているページだけキャンバスを載せる・背景は裏のキュー（Canvas/PageCanvasView.swift）。
- ペンを離すたびに、ページの全部の線を変換・比べていた（線の多いページで書くほど重くなる）。部分消しは動かすたびに全部を読み直していた。
  元に戻す対象になったページのキャンバスは外さず、スクロールするほど溜まっていた。
  → 今回直した: 前に読んだ線を覚えて変わった線だけを直す（Canvas/InkBridge.swift `InkStrokeDiff`）。部分消しの読み直しは消し終わりにまとめる。
    元に戻す履歴が指すキャンバスは捨てずに画面から下ろし（描く面のメモリを返す）、履歴が空になれば捨てる（Canvas/PageCanvasView.swift）。
  → まだ: 下ろしたキャンバスそのもの（PKDrawing）は、元に戻す履歴がある間は残る。PencilKit の履歴をページごとに消す口が無いため。
- 拡大すると線がぼやける（6692ca6）。
  → 済み: PencilKit の zoomScale で描き、PDF は拡大が止まったら描き直す。
- 「画質が少し低い」（本人）。一覧の絵が幅 480 画素で、2〜3倍の画面では引き伸ばしていた。
  → 今回直した: 一覧 720・ページ一覧 540 画素に。覚えておく量は大きさ（96MB）で決める
    （List/NoteThumbnailRenderer.swift・Editor/PageListViewController.swift）。
  → まだ: スキャン・共有で作るページの画像は長辺 2048 画素。iPad 13インチの縦では少し引き伸ばす。
    ページの座標（線の太さ）に関わるので、今回は触らない。

## 迷う・分からない
- 機能が多すぎて場所が分からない（本人・3c15f07 で道具を絞った）。
  → 済み: 表に出すのは書く間に何度も使うものだけ、残りは「⋯」、名前で探す「機能を探す」⌘K（configureToolbar）。
- ノートからライブラリへ戻れない（本人）。
  → 済み: 左上の＜・左端の指スワイプ・⌘[（982e438）。
- ノートを開き直すと、いつも1ページ目に戻る（Flutter は前のページから開いていた。作り直しで抜けていた）。
  → 今回直した: ページの id で覚えて、そこから開く。検索などが頼んだページが先（Editor/LastPageMemory.swift）。
- 名前を変えても、ウインドウの名前（App スイッチャー・Mac）が古いまま。
  → 今回直した: 名前の変更でウインドウの名前も替える。
- エラーの生の文字列を出す（a278968）。ファイルの失敗で英語の説明がそのまま出ていた。
  → 今回直した: 何が起きたかと次の手を日本語1文に（Platform/FileErrorText.swift）。
- 接続の合言葉が2つ・「リクエストがタイムアウトになりました」だけの赤いエラー・4G で家の Wi-Fi か WireGuard の案内が無い（本人）。
  → 別の作業（Settings/Connections・AI のエラー文）。
- 消すと戻せない（e08b8fe 段2）。
  → 済み: ゴミ箱と「元に戻す」（Library/）。
- 何もない時に白い画面（空の状態）。
  → 済み: 一覧・ページ一覧・検索に UIContentUnavailableConfiguration。

## まだ（次にやるなら）
- 同期の知らせで読み直すと、元に戻す履歴が消える。Flutter の e1b6746 のように、部品ごとに差し替える（丸ごと入れ替えない）のがよい。
- 秘書が書いた時に入力中の文字があると、まだ読み直しで消えることがある（同期の知らせだけ直した）。
- AI の答えを遅くしない（本人）: 速さの計測は AI/ の作業で。
