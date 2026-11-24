# Wi-Fi のときの先取り保存と、アップロード後の自動文字起こし(2026-11-24 Opus)

依頼票 T-20261124-04。本人: 「Wi-Fiにつながっている間、常に最新のノート(ページ画像を含む)を端末に入れておき、外で開いたときにロード画面が出ないようにする」「文字をコピー・検索しようとしたときにその都度文字起こしするのをやめ、アップロードされたあと自動で文字起こしする」。

## いまあるもの(0.5.84)
- ノートの中身(線・文字・メタ)は同期で全部手元に入る。ページの画像だけ、開いたときに `StudyRepository.ensureImageBytes` がサーバーから取ってくる(=ロード画面)。
- `StudyRepository.prefetchAllImages()`(0.5.84): パソコン(macOS/Windows/Linux)だけ、受信のたび(`homeSync.afterPull`)にゴミ箱以外の全ノートの画像のうち手元に無いものを、新しいノートから順に1枚ずつ取ってくる。テスト `test/image_prefetch_test.dart`。
- 文字の選択(コピー・調べる): `editor_canvas.dart` の `_ensureTextLayout` → `PageTextLayoutService.layoutFor`(iOS だけ。ページ画像+手書きを Vision で読む。結果はメモリだけ=開き直すたびに読み直し)。macOS は「文字の選択はiPad・iPhoneで使えます」。
- 検索: `search_screen.dart` がページの `extractedText`(JSON `txt`)を使う。無いページは手動で AI(`ClaudeService.extractPageText`)に読ませる。
- Vision: iOS・macOS とも `TextLayoutRecognizer.swift`(チャンネル `study_app/live_text`、`recognizeLayout`、`chars` 付き。`lite: true` で行だけ)。

## 1. 先取り保存(すべての端末)
- 設定(端末ごと・settings box、同期しない)「ノートを前もって保存」: `off` / `wifi`(Wi-Fi のとき) / `wifiCharging`(Wi-Fi で充電中のとき) / `always`。
  既定: パソコン `always`、iPhone・iPad `wifi`。設定画面の「自宅サーバー・同期」の近くに置く(Apple の設定アプリの「モバイルデータ通信を使用」と同じ並び)。
- 依存を足す: `connectivity_plus`(Wi-Fi か)、`battery_plus`(充電中か)。iOS は pod install も。
- `prefetchAllImages` を全端末で使う。始める前と**1枚ごと**に条件を確かめ、外れたら止める(Wi-Fi が切れた・充電をやめた)。
  Wi-Fi に戻ったら(connectivity の変化)もう一度始める。受信のたび(afterPull)と起動時にも始める。
- 取る順番: 新しく更新されたノートから。iPhone・iPad では画像を 2 並列まで。
- 大きいノート(379 ページなど)もそのまま全部取る(画像1枚 0.2〜1MB)。設定画面に「手元に保存した量: 1.2GB」を出し、「手元の画像を消す」(サーバーにあるものだけ消す。送っていないものは消さない)ボタンを付ける。
- 2つ目以降のウィンドウ(`AppWindows.isHost == false`)では動かさない(ホストだけ)。

## 2. 自動の文字起こし(アップロード後)
- だれがやるか: Vision のある端末(macOS・iOS)。macOS は常に、iOS は 1 の条件(先取りしてよいとき)を満たしている間だけ。ホストのウィンドウだけ。
- 何をするか: ゴミ箱以外のノートの、画像のあるページで、まだ「文字の配置」が無いもの(下の `tlk` が無い、または `tlk` が今の `imageKey` と合わない)を、新しいノートから順に 1 ページずつ:
  1. ページ画像だけ(手書きは重ねない)を Vision `recognizeLayout`(chars 付き)で読む。
  2. 結果(行の文字・枠・文字ごとの枠、0〜1 の正規化座標)を JSON にして blob `txl-<imageKey>` として手元(ImageFiles)とサーバー(uploadBlob)に置く。
  3. ページに `tlk`(= その blob のキー)と、`txt`(extractedText。行を改行でつないだ全文)を書く。**ページのほかの部分は触らない**。保存は今の同期の仕組み(部品ごとの版・CRDT、`doc_crdt.dart`)を通し、開いている端末の書き込みを消さないこと。開いているノートなら `DocumentController` 経由、閉じているなら repository の JSON 更新(`updateLocalDocument` のような merge 付きの経路)で。新しいフィールドは `models.dart` の `toJson/fromJson` に足し、CRDT のページのスカラー項目として扱われることを確かめる。
- 2 台が同じページを読んでも、キーが `imageKey` から決まるので結果は同じ(上書きしてよい)。
- 先取り(1)は `tlk` の blob も取ってくる(`imageKeysOfJson` とは別に、`tlk` も集める。消すときの参照扱い=ほかのノートが使う画像を消さない仕組みにも足す)。
- 文字を読ませている間も画面を止めない(1 ページずつ、間に `await Future.delayed`)。

## 3. 使う側
- 文字の選択(`_ensureTextLayout`): ページに `tlk` があれば、手元(無ければサーバー)の blob から `PageTextLayout` を作ってすぐ使う(Vision を呼ばない)。macOS でもこの経路なら選べるようにする(「iPad・iPhoneで使えます」は `tlk` も Vision も無いときだけ)。
  手書きの文字の選択は今までどおり(iOS で、`tlk` が無いときの Vision 経路)。`tlk` があるときは印刷の文字だけ選べればよい。
- 検索: `txt` が自動で入るので、そのまま検索できる。検索画面の「AIで読み取る」は `txt` の無いページだけに残す。
- 目次づくり(`toc_collector.dart`)も、`txt` があるページは Vision を呼ばない(すでにそうなら確かめるだけ)。

## 4. 秘書の命令(新しい機能は命令も足す決まり)
- `prefetch_status`(読むだけ・`device` 指定): その端末の設定・手元に保存した量・残りの画像の数・文字起こしの済み/残りのページ数。`secretary_action_defs.dart` に足す。

## 受け入れ条件(テスト)
- 設定ごとに、条件(Wi-Fi・充電)を満たさないと取りに行かない/途中で外れたら止まる(connectivity・battery は差し替えられるようにする)。
- 文字起こし: `tlk` の無いページだけ読む、`imageKey` が変わったら読み直す、結果でページの `tlk`・`txt` だけが変わり、ほかの端末の線の書き込みと同時でも消えない(CRDT のテスト)。
- 文字の選択が `tlk` から作られ、Vision を呼ばない。
- 既存の全テストが通る。`flutter analyze` で新しい warning を出さない。
