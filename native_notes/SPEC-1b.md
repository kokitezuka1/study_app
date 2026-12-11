# 段1b: 線の描画を PencilKit に置き換える

本人の実機での感想（12/11）:
- ラグはない。
- 書き終わるたびに画面がフラッシュする（書いている途中の線から、書き終わった線の描画へ切り替わる瞬間）。
- 線がカクカクしている（点を直線でつないでいるだけ）。
- 「PencilKit を使うなら、こういう所こそ再現して」。

## 方針
自前の線の描画（書いている途中の線・タイル描画・消しゴムの当たり判定）をやめ、Apple の PencilKit に任せる。
線のなめらかさ・書き終わりの切り替え・消しゴム・拡大時のくっきり感を、Apple 純正（メモ・フリーボード）と同じにする。

## やること
1. 各ページに `PKCanvasView` を1枚ずつ置く（ページの大きさ＝今と同じページ座標。キャンバス自身のスクロールと拡大は止める）。
   外側のスクロールビュー（今の縦並び・6pt のすき間・0.5〜5倍の拡大）はそのまま使う。
2. `drawingPolicy = .pencilOnly`（指はスクロールと拡大だけ。今と同じ）。
3. ツール: ペン1・ペン2 は `PKInkingTool(.pen, color:, width:)`（今の色と太さを引き継ぐ）。消しゴムは `PKEraserTool(.vector)`（線ごと消す＝今と同じ）。
   上のツールバーは今の自前のものを使う（PKToolPicker は出さない）。Pencil のダブルタップ／スクイーズは今のまま。
4. 元に戻す／やり直す: PencilKit のキャンバスの undoManager を使い、ページをまたいでも1つの順番で戻るようにする
   （画面に1つの undoManager を共有させる）。
5. 拡大: 拡大が止まったら、見えているキャンバスの `contentScaleFactor` を「画面の倍率 × 今の拡大率」にして、くっきり描き直させる。
   見えていないページのキャンバスは作らない／外す（ページ数が多くても軽く）。
6. 保存の形は変えない（Dart の Stroke と同じ JSON）。
   - 読み込み: Stroke の points / pressures / color / width から `PKStroke`（PKStrokePath, PKStrokePoint）を作る。
   - 書き出し: `canvasViewDrawingDidChange` のたびに、そのページの `PKDrawing.strokes` を Stroke に変換（点は PKStrokePoint.location、
     筆圧は force、太さは ink の幅）。0.5秒まとめて裏のキューで保存（今と同じ）。
   - 往復しても線が消えない・ずれないこと（座標・色・太さ・点の数がほぼ保たれる）をテストする。
   - 変換で失われるもの（PencilKit の形の細部など）は README に書く。
7. 自前の描画コード（途中の線のレイヤー・タイル・当たり判定）で使わなくなったものは消す。

## 確かめ方
- 単体テスト: Stroke ⇔ PKStroke の往復、ページをまたいだ元に戻す、保存。
- UI テスト: 今の2本（右から左・左から右に線を引く、元に戻す）が通ること。シミュレーターは Pencil を出せないので、
  DEBUG の `-UITestFingerInk` のときだけ `drawingPolicy = .anyInput` にする。
- `xcodebuild test -scheme PrintNoteNotes -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5)'` で全部通る。
- スクリーンショットを `screenshots/` に（線がなめらかなことが見えるように、曲線を描く UI テストを1本足して撮る）。
