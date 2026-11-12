# 全体の見直し(2026-11-12 Opus)— 文字が消える・重い・不要なコード・直感的な操作

本人の依頼: 「必要ないもの・簡略化できるものを探して」「一度書いた文字が消される、重いなど洗いざらいチェックして全体的に向上」
「長押しで詳細な設定、ドラッグ&ドロップなど、他のアプリにある直感的な動きがない」。
大原則は goodnotes-parity-spec §00(指定のない動きは Goodnotes / Apple 純正と同じ)。

作業の決まり(全段共通):
- `flutter analyze lib test` 新しい指摘なし、`flutter test` 全部通る(直したものにはテストを足す)。
- iOS / macOS のビルドと端末へのインストールはしない(司令塔がまとめてやる)。pubspec の version は上げない。
- 自分の worktree のブランチにコミットする(メッセージは日本語で何をしたか)。
- 日本語のコメント・周りの書き方に合わせる。

---

## 段1 文字・線が消える(最優先)

1. **編集中のテキストボックスが、他の端末/ウィンドウの変更の受信で消える**(確認済み)
   `document_controller.dart` `_onRemoteChange`(約2416行)は「直前2秒に保存した」かだけを見る。テキスト入力は `_save()` を呼ばないので、
   打っている途中でもノートが `_replaceContent(fresh)` で入れ替わる。`TextNote` は `==` が無いので `editor_canvas.dart` の
   `t == _editingTextNote`(約3531行)が外れ、TextField が消え、確定は古いオブジェクトに書かれて失われる。
   → (a) 入力中の文字を逐次 `note.text` に反映し、保存を予約する(コントローラーに `markTextEdited(note)` のような口を作り、
     `_lastLocalEdit` を更新して `_save()` を予約。IME の変換中でも controller.text は触らない=読むだけ)。
     (b) テキスト編集中は `_onRemoteChange` を後回しにする(コントローラーに `editingTextNoteId` を持たせる)。
     (c) 入れ替わった後も id で編集中の箱をつなぎ直す(比較は id で)。
2. **入力中の文字が、裏に回す・強制終了で保存されない**: 1(a) で解決。加えて `document_screen.dart` の
   `didChangeAppLifecycleState` で、編集中の箱を確定してから `flush()`。
3. **「元に戻す」1回で、打った箱ごと消える**: 文字の確定時に「前の文字に戻す」を取り消しの履歴に積む
   (新しい箱なら作成と1つにまとめる)。元に戻す/やり直しの前に編集中の箱を確定する。入力中は2本指タップの取り消しを無視。
   やり直し(`_restorePages`)後も id でつなぎ直す。
4. **手のひらで「元に戻す」が走り、直前の線が消える**: `editor_canvas.dart` 約1734行 `_fingerGestureDown(e)` が
   手のひら除外(約1759行 `shouldRejectPointer`)より前。Pencil を最後に使ってから1秒以内、または手のひら除外が効いている間は
   2本指/3本指タップの取り消し・やり直しを無視する。
5. **2台で同時に編集すると相手の書き込みを古い内容で上書きする**: 受信を後回しにしている間に自分が保存するとき、
   Hive の最新(`_repo.documentById`)とページ単位で統合してから書く(`HomeSyncEngine.unionPages` を使う)。
   受信の反映も丸ごと入れ替えではなくページ単位で統合する(手元で未保存の変更を残す)。
6. **統合で同じ id の要素は相手が必ず勝つ**(`home_sync_engine.dart` `unionPages` 約343行): 少なくとも textNotes は
   手元と相手で text が違うとき、手元がまだ送っていない変更なら手元を残す。要素に更新時刻があればそれで、無ければ足してよい
   (models の fromJson/toJson は古いデータでも読めること)。
7. **ページの並び(pageIds)が時刻だけで丸ごと決まり、同時に足したページが消える**(約683〜696行): pageIds は
   和集合(相手の並び+手元にしかないページを手元の位置に)。削除はページの deleted 記録で判断。単語帳・目次など id のあるリストも和集合。
8. **検索画面の文字の取り込みが古いノートで上書き保存**(`search_screen.dart` 約78〜162行): 保存の直前に
   `repo.documentById` で読み直し、`handwrittenText`/`extractedText` だけ書き込んで保存。
9. **受信の取り込み中に書いた分が上書きされる**(`home_sync_engine.dart` 約596→725行): 読み込み・統合・書き込みを
   ドキュメント書き込みの直列キュー(`_enqueueDocumentWrite` 等)の中で一続きに、書く直前に読み直す。
10. **重なり順の要素に Key がない**(`editor_canvas.dart` 約3054〜3091行): `KeyedSubtree(key: ValueKey(id))` を付ける。
11. **下書きが閉じると消える**: 付箋ラベルのシート(`document_screen.dart` 約145行〜)、予定の作り直しの要望欄
    (`agenda_screen.dart` 約89行)、秘書のパネルの入力(`secretary_flight.dart` 約356行)は、閉じても下書きを
    メモリ(またはHive)に残し、次に開いたとき戻す。スワイプで閉じたシートは入力を保存する(Apple のメモと同じ)。
12. **予定のチェックが2台で片方消える**(agendaChecks が日付ごとのまとまりを後勝ち): 項目ごとに統合(和集合、外した記録は時刻で)。

## 段2 直感的な操作(Goodnotes / Apple と同じに)

共通部品(先に作る):
- `apple_design.dart` の `Pressable` に `onSecondaryTapUp`(右クリック=長押しと同じ)を足す。
- 共通の「長押し/右クリックのメニュー」`showItemContextMenu`: iOS/iPadOS は Apple 式(`CupertinoContextMenu` か、
  押した位置からの Apple 風ポップアップメニュー)、Mac は右クリックの位置に `MenuAnchor`。下から出るシートのメニューを置き換える。
- 削除の流れを1つに: ふだんは「すぐ消す+『元に戻す』のスナックバー」。戻せないもの(ゴミ箱を空にする、録音の削除)だけ確認ダイアログ。

画面ごと:
- ライブラリ: ノート・フォルダの長押し/右クリックでメニュー(開く・新しいウインドウ・名前変更・**複製**・移動・**PDFで書き出し/共有**・
  ゴミ箱)。長押しして動かすとドラッグ(今のフォルダへのドロップは残す)。フォルダもドラッグで別のフォルダへ。
  フォルダへ移したスナックバーに「元に戻す」。フォルダ削除もゴミ箱/元に戻す方式にそろえる。
  キー: ⌘N 新規、⌘F 検索、⌘A すべて選択(選択モード中)、Esc 選択をやめる、Delete/⌘⌫ ゴミ箱へ。ゴミ箱のカードは長押しで復元/削除。
- ツールの帯・ペンケース: **ツールのボタンを長押し/右クリック=そのツールを選んで設定を開く**(選ばれていなくても)。
  色の丸の長押し=「色を編集/削除」のメニュー(`pen_slot_panel.dart` 約387行の「長押しで即削除」はやめる)。
  ペンケースの行を長押し=複製・削除のメニュー。
- 予定(`agenda_screen.dart`): リマインダーと同じく **丸=完了、行のタップ=詳細**(今は行のどこでも完了になる)。
  右スワイプ=完了、左スワイプ=明日へ/削除。長押し=メニュー(詳細・明日へ・削除)。
- 目標・単語リスト: 左スワイプで削除+元に戻す。長押しメニュー。単語リストの即削除をやめる。
- 単語カードの学習: 左右スワイプで評価(左=もう一度、右=できた。カードが傾いて飛ぶ)、⌘Z で直前の評価を取り消す。
  束の長押し/右クリックでメニュー(名前変更・リセット・削除 など今ある機能を集める)。
- 秘書・ノートのAIチャット: メッセージの長押し=メニュー(コピー・文字を選ぶ・(自分の発言なら)もう一度送る)。
  今の「長押しで即コピー」はやめる。
- 目次(`note_popovers.dart` 約413行): 長押しでメニュー(名前変更・削除)、× の即削除をやめる。

## 段3 重さ(段1のあとにやる。段1と同じファイルを触るため)

H1 保存のたびに全ノートを変換し直して一覧を作り直す(`repository.dart` 約292行 `_documents.watch().map((_) => _localDocs())`)
 → 変わった key だけ差し替え、一覧はメタ情報だけで作り直さない。
H2 保存・同期の重い計算(toJson・fingerprint・fromJson)が UI スレッド → 変わったページだけ、重いものは `Isolate.run`。
H3 ノート画面の最上位の `Consumer<DocumentController>`(`document_screen.dart` 約3894行)と `editor_canvas.dart` 約2878行の
 `context.watch` → `Selector`/`context.select` で必要な値だけ購読。1画ごとに画面全体を作り直さない。
H4 確定済みの線を毎フレーム全部描く(`page_painter.dart`)→ 線を確定したときだけ画像(toImageSync)にして、それを描く。
H5 キャンバスの上の液体ガラス(BackdropFilter+シェーダー)が何枚も重なる → `BackdropGroup` でまとめる、操作中(拡大・移動・書いている間)は止める。
H6 投げ縄で選んだ線のドラッグで毎フレーム全部作り直す → 選んだ線を別レイヤーで Transform、指を離したら確定。
H7 サムネイルが同期読み込み+フル解像度デコード → 非同期、`ResizeImage`、`RepaintBoundary`。
H8 起動時の await を並列化・後回し(通知・iOS連携・タイムゾーン)。
M1 秘書の「考え中」パルスがガラスの中で Opacity を毎フレーム変える → ガラスの外の小さな点にする。
M2 秘書の10秒ごとの notifyListeners と、build での読み直し → 結果をキャッシュ、`ListView.builder`。
M5 `LibraryScreen.build` での全件走査・並べ替え → Provider で変更時に1回。
録音中の1秒ごとの通知 → 経過時間だけ別に購読。

## 段4 不要なコード(最後)

消してよい(動きは変わらない): `lib/widgets/tool_palette.dart`、`lib/data/page_bytes.dart`、`lib/graphify-out/`、
document_controller の `translateStrokes`・`_shiftPoints`・`moveSelection`・`duplicateStrokes`・`setMarkerStickerColor`・`clearStickerHints`、
`import_service.pickSingleImage`、`agenda_service.isPreview`、`note_ai_editor.layoutOf`、AppleDesign の未使用の色17項目、
`document_screen._noteView` の AppBar 内の実行されない分岐(AppBar は phoneLayout のときだけ作られる)、
`library_screen` の `case 'sync'`・`_openSyncSheet`・`sync_sheet.dart`(テストも)、`_toolbar` の AppleToolPalette 2回書き、
600px でポップオーバー/シートを分ける同じ分岐3か所を1つの関数に、日付 yyyy-MM-dd の重複。
判断待ち(触らない): 旧 Firebase 一式、`glass_preview.dart`、`gemini_key.dart`。
