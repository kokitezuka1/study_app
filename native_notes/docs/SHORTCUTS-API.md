# 外からの操作（ショートカット・Siri・Apple Intelligence・printnote://）

この端末の中で、ほかのアプリや Siri からノートを読んだり書いたりするための口。
中身は秘書と同じ「命令の表」（`SecretaryActionRegistry`）を通るので、秘書に命令が増えると、外からも同じ名前で使える。

## 守ること

| 命令 | しない | 毎回確認（既定） | 許可する |
|---|---|---|---|
| 読むだけ（一覧・検索・中身を読む） | 動く | 動く | 動く |
| 書く（作る・足す・直す） | 断る | 確かめる | そのまま動く |
| 消す系（ゴミ箱へ・ページを消すなど） | 断る | 確かめる | 確かめる |
| リンク（printnote://）からの書き込み | 断る | 確かめる | **必ず確かめる** |

- 設定: 設定 > 外からの操作 >「外からの書き込み」。
- リンクで結果をほかのアプリへ返す（x-success など）ときは、読むだけの命令でも確かめる（中身が外へ出るので）。
- ロックしたノートは、外から読んだり変えたりしない（一覧と検索では題だけ出る）。
- 書いたものは「外からの変更」（設定 > 外からの操作）に残り、1件ずつ元に戻せる。戻したことも、さらに戻せる。
  同じノートをあとで変えていたら、新しいほうから戻す。記録は最大300件。
- 完全な削除はしない（ノートはゴミ箱へ）。ノートを作った操作を戻すと、そのノートはゴミ箱へ入る。
- 端末の指定が要る命令（`open`）と `restore_snapshot` は外からは使えない（開くのは下の「ノートを開く」・`printnote://open`、戻すのは「外からの変更」から）。

## ショートカット・Siri（App Intents）

ショートカットアプリの「ノート試作」に並ぶもの。

| 名前 | 受け取る | 返す |
|---|---|---|
| ノートの命令を実行 | 命令の名前、引数（JSON） | 文（1行目が結果、2行目から JSON） |
| ノートの命令の一覧 | なし | 使える命令の一覧（JSON） |
| ノートを作る | 題、文字（省略可） | 作ったノート |
| ノートに文字を足す | ノート、文字、ページ（省略は1ページ目） | 結果の1行 |
| ノートを探す | 探す語 | 当たったノート・ページ・前後の文字 |
| ノートの文字を読む | ノート、ページ（省略はすべて） | ノートの文字 |
| ノートを開く | ノート、ページ | （アプリが開く） |
| 単語カードを足す | 表、裏、束（省略可） | 結果の1行 |
| 予定を足す | 題、期限 | 結果の1行 |
| 今日の復習を始める | なし | （アプリが開き、今日の復習をすぐ始める） |

- 「単語カードを足す」「予定を足す」は、秘書の命令の表にカード・予定の命令があるときだけ動く（無ければ「まだ外から〜できません」）。
- Siri の言い方の例:「ノート試作でノートを作る」「ノート試作で〈ノート〉を開く」「ノート試作でノートを探す」。
- 「ノート」は題・教科・フォルダで探して選べる。ゴミ箱のノートは出ない。

### 「ノートの命令を実行」の例

命令の名前 `text_add`、引数:

```json
{"note": "ノートの id", "page": 2, "text": "光合成のまとめ"}
```

ノートの id は `notes_list` で調べる（`{"query": "生物"}` のように題で絞れる）。命令の名前と引数は「ノートの命令の一覧」か、設定 > 外からの操作 >「命令の一覧（JSON）をコピー」で見られる。

## リンク（printnote://）

### ノートを開く

```
printnote://open?note=<ノートのid>&page=<1から数えたページ>
```

`page` は省略できる。ロックしたノートは Face ID などで確かめてから開く。

### 命令を動かす（x-callback-url）

```
printnote://action?name=<命令>&args=<JSONを%で逃がしたもの>&x-success=<返し先>&x-error=<返し先>&x-cancel=<返し先>
printnote://x-callback-url/action?...   （同じ意味）
```

- `args` は JSON のオブジェクト。`+` は `%2B` に逃がす（そのままだと空白と読まれることがある）。
- 成功: `x-success` に `result`（結果の1行）と `data`（JSON）を足して開く。
- 失敗: `x-error` に `errorMessage` と `errorCode`（1 = エラー、2 = 本人がやめた）を足して開く。
- やめた: `x-cancel` があればそれを開く（無ければ `x-error` に errorCode=2）。
- 返し先が無いときは、アプリの中に結果を出す。
- `javascript:`・`file:`・`data:` の返し先は受け付けない。

例（ノートを作る）:

```
printnote://action?name=note_create&args=%7B%22title%22%3A%22%E8%8B%B1%E5%8D%98%E8%AA%9E%22%7D
```

例（一覧を読んでショートカットへ戻る。返し先があるので確かめる）:

```
printnote://action?name=notes_list&x-success=shortcuts://
```

## 作り（Swift）

- `NotesApp/Intents/ExternalAccessPolicy.swift` — 出どころ・設定・許し方の決まり（`ExternalAccessPolicy.decide`）。
- `NotesApp/Intents/ExternalActionRunner.swift` — 命令の表を通して動かす（`prepare` → 確かめる → `commit`）、控えと記録、元に戻す。
- `NotesApp/Intents/ExternalActionLog.swift` — 「外からの変更」の記録（Application Support/External/actions.json）。
- `NotesApp/Intents/ExternalURL.swift` — リンクの読み方・返し先の作り方・`ExternalURLHandler`・`ExternalOpenRouter`。
- `NotesApp/Intents/NoteAppIntents.swift` — `NoteEntity` とショートカットの口、Siri の言い方（`PrintNoteShortcuts`）。
- `NotesApp/Intents/ExternalNoteCatalog.swift` — 一覧・検索・本文（読むだけ）。
- 画面: `ExternalAccessSettingsViewController`（設定）、`ExternalActionLogViewController`（外からの変更）。
