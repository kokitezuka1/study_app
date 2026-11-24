# 秘書がアプリ内のすべてを操作できるようにする(2026-11-13 Opus)

本人: 「秘書にもっと権限を持たせて。アプリ内のあらゆるものを操作できるようにしてほしい」。

## 方針
- 秘書(サーバーの secretaryd・MCP・Remote Control の秘書)は、**アプリの命令の口**を通してアプリ内のものを何でも操作できる。
- 実行するのはアプリ(どれかの端末)。アプリ自身の処理を使うので、同期(部品ごとの版)・元に戻す・画面の更新がそのまま効く。
- 権限は SECRETARY-DESIGN §5 の **A(自分でやる・あとで報告・元に戻せる)**。ただし次の2つだけは残す(安全の線):
  1. **消したら戻せない操作はしない**。ノートの削除はゴミ箱へ、ページ・カード・予定などの削除は「元に戻す」の控えを取ってから。ゴミ箱を空にする・完全に削除はしない。
  2. 自宅サーバーの接続設定・合言葉・同期のオン/オフは触らない(秘書自身の通り道が切れる・秘密に触れるため)。
- 元に戻す: どの命令も、**実行の直前に、触るものの控え(スナップショット)を kv に保存**し、結果に「戻す命令」を付ける。
  秘書の undo 一覧(kv `secretary:undo`)とアプリの「元に戻す」ボタンの今の流れで戻せる。

## 通り道(kv。サーバー・コレクションの変更なし)
| key | 書く人 | 中身 |
|---|---|---|
| `secretary:appActions` | アプリ | 命令の一覧(名前・説明・引数の型・読むだけか・端末の指定が要るか)と `version`(一覧の指紋)。起動時と一覧が変わったとき |
| `secretary:appcmd:<id>` | 秘書 | `{id, action, args, at, origin, reason, device?, expires}`。id は `c-YYYYMMDD-HHMMSS-xxxx` |
| `secretary:appres:<id>` | アプリ | `{id, state: running/done/failed, ok, summary(日本語1行), data(読むだけの命令の結果), error, inverse: {action, args}?, device, at}` |
| `secretary:appsnap:<token>` | アプリ | 戻すための控え(触る前のノート・束・設定などの JSON)。30日で消してよい |
| `secretary:presence:<device>` | アプリ | `{at, foreground, platform, name}`。前面に来たとき・前面の間5分ごと |

- アプリは `onKv('secretary:appcmd:')` で受け取り(起動時に届いていた分も同期エンジンの受け口待ちで受け取れる)、
  `appres` が無い・期限内なら実行する。最初に `appres` を `state: running, device` で書いてから実行(他の端末は running を見たら手を出さない)。
- **同じ命令を2台が実行しても壊れない**こと: 新しく作るもの(ノート・ページ・カード・テキストボックスなど)の id は命令の id から決める
  (`<cmd id>-<n>`)。切り替えではなく「〜にする」(checked=true など)の形にする。同期で重なっても1つになる。
- `device` の指定がある命令(画面を開く・設定など端末ごとのもの)は、その端末だけが実行する。秘書は presence で前面の端末を選ぶ。
- 期限(既定24時間)を過ぎた命令は実行せず `failed`(期限切れ)を書く。

## 命令の一覧(アプリ側 `lib/data/secretary_actions.dart` に登録表として作る)
読むだけ(控えなし): `notes_list`(フォルダ・教科・更新日・ページ数)、`note_read`(題・各ページの文字=テキストボックス・手書きの読み取り・抽出文字・付箋)、
`folders_list`、`decks_list`、`deck_read`(カードと進み具合の要約)、`agenda_read`(日付)、`goals_list`、`vocab_list`、`settings_read`、`devices_list`(presence)、`prefetch_status`(その端末の「ノートを前もって保存」の設定・手元の量・残りの画像・文字起こしの済み/残り。`device` 指定)。

書く(すべて控え → 実行 → 戻す命令を返す):
- ノート: `note_create`(題・フォルダ・教科・用紙)、`note_rename`、`note_move`(フォルダ)、`note_set_subject`、`note_duplicate`、`note_trash`、`note_restore`(ゴミ箱から)。
- ページ: `page_add`(位置・用紙)、`page_delete`(控えあり)、`page_move`(並べ替え)、`page_set_template`。
- 中身: `text_add`(ページ・位置・文字・大きさ)、`text_edit`、`text_delete`、`outline_add` / `outline_rename` / `outline_delete`、`sticker_add`(暗記付箋。既存の作り方を使う)。
  手書きの線そのものは作らない(文字はテキストボックスで入れる)。
- フォルダ: `folder_create` / `folder_rename` / `folder_color` / `folder_delete`(中のノートは未分類へ。控えあり)。
- 単語カード: `deck_create` / `deck_rename`、`card_add` / `card_edit` / `card_delete`(どの束でも)、`card_reset`(進み具合を戻す)、テスト範囲の設定(今ある機能)。
- 予定: `agenda_check` / `agenda_uncheck`、`agenda_hide` / `agenda_unhide`(日付・項目)。
- 目標・単語リスト: `goal_add` / `goal_edit` / `goal_delete`、`vocab_add` / `vocab_delete`。
- 設定: `setting_set`(キーを列挙した許可リスト: テーマ・ページ送り・ペンの種類と色・ツールバー・並べ順・文字の既定 など。値の型を確かめる)。
- 画面: `open`(`device` 指定。ノートとページ・単語カードの束・予定・秘書タブなど。前面にある端末で開く)。
- 共通: `restore_snapshot`(token)= 戻す命令。控えの内容に戻す(その後に本人が直したところは、部品ごとの版で新しい方が残る)。
- 足していく決まり: 新しい機能を作ったら、ここに命令を足す(秘書が使えない機能を作らない)。

各命令は、引数の型と存在(ノート id など)を確かめ、だめなら `failed` と理由を返す。命令1つで触るのは1つのノート/束まで。

## サーバー側(~/secretary)
- `act.py` に `app_do(action, args, reason, device=None)`(A)。kv `secretary:appcmd:<id>` を書き、`appres` を待つ(最大90秒。来なければ「端末が開いたら実行」と返し、後で結果を拾う)。
  書く命令は実行後に undo 一覧へ(戻し方 = 結果の inverse を新しい命令として出す)。日誌に「自律: アプリ …」。1日の上限 60件(読むだけは数えない)。
- `think.py`(頭脳)と会話・Remote Control の指示に、`secretary:appActions` の一覧(名前と1行の説明)を渡し、アプリの操作を計画できるようにする。
- MCP: `app_actions()`(一覧)、`app_do(action, args, reason, device)`、`app_result(id)`。Remote Control の秘書と音声から使える。
- SECRETARY-DESIGN §5: A の表に `app_do`(アプリ内の操作すべて・控えと戻す命令つき・60件/日)。C の「消したら戻せない操作」はそのまま。
  「アプリ(Flutter)のコードを書く」は C のまま(操作はできるがコードは書かない)。

## 受け入れ条件
- アプリ: 全命令のテスト(引数の誤り・存在しない id・控え→戻すで元どおり・2回実行しても1つ)。期限切れ・device 違いは実行しない。
  presence と appActions を書く。起動前に届いていた命令も実行される。
- サーバー: app_do が appcmd を書き、appres を拾って undo 一覧に入れ、戻すで inverse が出る。上限・静かな時間(自律の動きはしない。本人の依頼はよい)。
