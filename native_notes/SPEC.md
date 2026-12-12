# ノート試作（Swift・別アプリ）仕様 — 段1

目的: プリントノート（Flutter）のノート機能だけを、Swift＋UIKitの別アプリとして作り、
iPadでの書き味・消しゴム・スクロールが Flutter 版より良くなるかを確かめる。
今のアプリ（study_app/）には一切触らない。

## 置き場所・名前
- フォルダ: `native_notes/`（リポジトリ直下）。プロジェクトは XcodeGen（`project.yml`）で作る。`.xcodeproj` は生成物なので git に入れない。
- 表示名: 「ノート試作」。Bundle ID: `com.kokitezuka.printnote.notes`。DEVELOPMENT_TEAM: `WKQ5X9RU93`。
- iPadOS 18 以上、iPad のみ（iPhone は段2以降）。Swift 6、UIKit（画面の外枠は SwiftUI でもよい）。
- 外部ライブラリは使わない（Apple の標準の仕組みだけ）。

## データの形（今のアプリと同じ形にする）
- 線は `study_app/lib/models/models.dart` の `Stroke` と同じ項目名・意味で持つ
  （id, color(ARGB int), width, isMarker, points[x,y], pressures?, shape? …）。
  ページは `StudyPage`、ノートは `StudyDocument` の必要な項目だけ（id, title, pages, 各ページの strokes）。
  `Codable` で JSON 保存し、キー名は Dart の toJson と一致させる（あとで今のアプリのノートを読めるように）。
- 座標はページの左上を原点とした「ページ座標」（今のアプリと同じ基準。models.dart と page_painter.dart を読んで合わせる）。
- 保存先: アプリの Documents/notes/<id>.json。書き終わって0.5秒後にまとめて保存（画面処理を止めない＝裏のキューで書く）。

## 段1でできること
1. ノートの一覧: 新規作成（白紙 A4 縦 1ページ）、開く、名前の変更、削除。
2. ノートの画面:
   - ページは縦に並べ、ページ間のすき間は 6pt。指1本で縦スクロール、2本指で拡大縮小（0.5〜5倍）。
   - 最後のページの下に「ページを追加」。
   - Apple Pencil で書く。指では書かない（指はスクロールと拡大だけ）。
   - ツール: ペン1、ペン2（それぞれ色と太さを覚える）、消しゴム（線ごと消す）。上部のツールバーで切り替え。
   - 元に戻す／やり直す。
   - Pencil のダブルタップ／スクイーズで「今のペン⇔消しゴム」（Apple の設定に従う＝UIPencilInteraction）。
3. 描画のしかた（ここが目的。必ず守る）:
   - 書いている途中の線: coalesced touches と predicted touches を使い、遅れなく描く。
   - 書き終わった線: ページごとに描画をまとめ（タイル or ページ単位のレイヤー）、見えているページだけ描く。
     書いている間に、書き終わった線を全部描き直さない。
   - 拡大中は、拡大が止まったら今の倍率でくっきり描き直す。
   - 消しゴムは、触れた線だけを消してそのページだけ描き直す。

## 段1でやらないこと（段2以降）
画像、暗記マーカー、投げ縄、テキストボックス、図形、定規、PDFの取り込み・書き出し、同期、今のアプリのノートの読み込み、Mac・iPhone。

## 確かめ方（担当が自分でやる）
- 単体テスト（XCTest）: JSON の読み書きが Dart の形と一致すること（models.dart の toJson を見て作った見本 JSON を読み書きして同じになる）、
  消しゴムの当たり判定、元に戻す／やり直す。
- `xcodebuild test` を iPad シミュレーター（iPad Pro 13-inch (M5)）で通す。
- シミュレーターで起動して、ノートを作って線を数本書く操作を UI テスト（XCUITest）で1本流し、スクリーンショットを `native_notes/screenshots/` に残す。
- 実機（iPad UDID 00008132-000909C10C0B801C）への入れ方はまだやらない（司令塔がやる）。

## 完了の条件
- 上の「できること」が全部動き、テストが全部通る。
- `native_notes/README.md` に、作り方（xcodegen → xcodebuild）と、ファイルの役割を短く書く。
- コミットは `native-notes` ブランチに。コミットの最後に担当モデルの Co-Authored-By を付ける。
