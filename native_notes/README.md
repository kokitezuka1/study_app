# ノート試作（native_notes）

プリントノート（Flutter, `study_app/`）のノート機能だけを、Swift＋UIKit の別アプリとして作り、
iPad での書き味・消しゴム・スクロールが Flutter 版より良くなるかを確かめるための試作です。
仕様は [SPEC.md](SPEC.md)（いまは段1）。

## 作り方

```sh
brew install xcodegen          # 初回だけ
cd native_notes
xcodegen generate              # NativeNotes.xcodeproj を作る（git には入れない）
open NativeNotes.xcodeproj     # Xcode で開く場合

# テスト（単体テスト＋UI テスト）
xcodebuild test -project NativeNotes.xcodeproj -scheme NativeNotes \
  -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5)'
```

UI テストのスクリーンショットは `screenshots/` に書き出されます（テスト結果にも添付）。

### シミュレーターで書くとき
シミュレーターには Apple Pencil が無いので、起動引数 `-fingerDrawing` を付けると指（マウス）でも書けます
（このときスクロールは2本指）。Xcode の Scheme → Run → Arguments に足してください。
UI テストは `-uiTesting` で起動し、同じく指で書けるようにしたうえで、保存先を `Documents/notes-uitest` に分けています。

## ファイルの役割

| ファイル | 役割 |
|---|---|
| `project.yml` | XcodeGen の設定（iPad のみ・iPadOS 18・Swift 6・Bundle ID など） |
| `Sources/App/AppDelegate.swift`, `SceneDelegate.swift` | 起動。一覧画面をナビゲーションに載せる |
| `Sources/App/AppEnvironment.swift` | 起動引数（`-uiTesting`, `-fingerDrawing`）と保存先 |
| `Sources/Model/NoteModels.swift` | `Stroke` / `StudyPage` / `StudyDocument`。キー名は Dart の toJson と同じ。段1で使わない項目は `extra` にそのまま持ち、書き戻しても消えない |
| `Sources/Model/JSONValue.swift` | 中身を決めない JSON の値、Dart の `_r2` 丸め、`newId()` |
| `Sources/Model/NoteEditor.swift` | 線を足す・消す・ページを足す、元に戻す／やり直す（画面と切り離してあるので単体テストできる） |
| `Sources/Model/NoteStore.swift` | `Documents/notes/<id>.json` への保存。書き終わって0.5秒後に裏のキューで書く |
| `Sources/Model/ToolSelection.swift` | ペン1・ペン2・蛍光ペン（種類・色・太さ・手ぶれ補正を覚える）・消しゴム、Pencil の切り替え |
| `Sources/Model/PenStyle.swift` | ペンの種類（ボールペン・万年筆・筆ペン・鉛筆・蛍光ペン）と書き味。今のアプリの pen_style.dart と同じ値 |
| `Sources/Ink/StrokeGeometry.swift` | 消しゴムの当たり判定（今のアプリの `_strokeHit` と同じ）と外枠 |
| `Sources/Ink/StrokeRenderer.swift` | 線を Core Graphics で描く（ふつうの線は中間点を通る2次ベジェ、筆圧インクは輪郭を塗る、図形、マーカーは乗算）。今のアプリの page_painter.dart と同じ見た目 |
| `Sources/Ink/InkEngine.swift` | 筆圧インクの輪郭を作る（今のアプリの ios/Runner/InkEngine.swift をそのまま持ってきた） |
| `Sources/Ink/StrokeStyle.swift` | 線の `ink` 設定（sen/gain/shp/pat/op/sp）と、図形の消しゴム判定用の線分 |
| `Sources/Ink/StrokeTileLayer.swift` | 書き終わった線のタイル描画（CATiledLayer） |
| `Sources/UI/NoteListViewController.swift` | ノートの一覧（新規・開く・名前の変更・削除） |
| `Sources/UI/NoteViewController.swift` | ノートの画面（縦スクロール・拡大・ツールバー・Pencil のダブルタップ／スクイーズ） |
| `Sources/UI/PageView.swift` | 1ページ。書いている途中の線（手ぶれ補正→筆圧インクの輪郭、今のアプリの InkOverlay.swift と同じ方式）と、消しゴムの入力 |
| `Tests/` | 単体テスト（JSON が Dart と同じ形・当たり判定・元に戻す／やり直す・保存・インクと図形の描画準備） |
| `UITests/` | UI テスト（ノートを作って線を書き、スクリーンショットを残す） |

## 描画のしかた（段1の目的）

- **書いている途中の線**: `PageView` の `CAShapeLayer`。coalesced touches で点を取りこぼさず、
  predicted touches の1点だけを足して遅れを隠す（書き始めの4点までは予測を使わない）。
  道筋は点が増えるたびに後ろへ足すだけで、300区間ごとに固定のレイヤーへ移すので、長い線でも重くならない。
- **書き終わった線**: `StrokeTileLayer`（CATiledLayer, 512px のタイル）。見えているタイルだけを裏のスレッドで描く。
  線を足した・消したときは、その線の範囲のタイルだけを描き直す。書いている間は書き終わった線を描き直さない。
- **拡大**: CATiledLayer が 0.5〜8倍の段を持ち、拡大が止まるとその倍率に合ったタイルを描き直す。
  書いている途中の線も、拡大が止まったら今の倍率でくっきり描く（`setRenderZoom`）。
- **消しゴム**: 触れた線だけを消し、その線の範囲だけを描き直す。1回なぞった分が「元に戻す」1回分。
- 書き終えた直後は、タイルが描き直されるまで 0.35 秒だけ線を別のレイヤーに残す（ちらつき防止）。

## 段1でまだ確かめていないこと

このコードはクラウド（Linux）で書いたため、Xcode でのビルド・テスト・実機での書き味は未確認です。
特に Swift 6 の並行性チェックで止まりそうな所:
- `StrokeTileLayer.draw(in:)` は裏のスレッドから呼ばれる（CALayer は MainActor ではない前提）。
- `PageInkSnapshot` は鍵（NSLock）で守った `@unchecked Sendable`。
