# ノートアプリのコネクタ(notes_connector.py)

秘書の MCP に足す道具。Duet(claude.ai)から、アプリを開いていなくてもノートアプリを読み、
予定と問題を足せるようにする。

## なぜ要るか

今の `app_do` は、アプリへの命令を kv `secretary:appcmd:` に置き、端末がアプリを開いたときに実行される。
読むだけの命令も端末待ちになる。また予定は「できた」「隠す」しかできず、問題は英語の演習しか足せない。

この道具は家のサーバーの PocketBase(同期済みのデータ)を直接読む・書くので、端末を待たない。

## 道具

| 名前 | 読む/書く | 中身 |
|---|---|---|
| `notes_search` | 読む | ノートの一覧(題・教科・フォルダ・ページ数・更新日)。語・教科・フォルダで絞る |
| `note_text` | 読む | ノート1冊の文字(テキストボックス・PDFなどの文字・手書きの読み取り・暗記付箋)、アウトライン、単語帳 |
| `decks_overview` | 読む | 束の一覧(枚数・覚えた・今日の復習・苦手・次のテスト)。`agenda_job.deck_list` と同じ |
| `deck_cards` | 読む | 束のカードと覚え具合。`only=due/weak/new` |
| `agenda_day` | 読む | 1日の予定とチェック |
| `problems_list` / `problem_read` | 読む | 問題(assignments)の一覧・中身・採点 |
| `agenda_item_add` / `agenda_item_remove` | 書く | 予定に項目を足す/外す(「Duetが足した予定」の時間帯) |
| `problem_add` / `problem_remove` | 書く | 問題ノート(問題・解答の Markdown)を足す/外す。`add_to_agenda` で予定にも |

### 書くときの決まり

- 触るのは Duet が足したものだけ(予定の項目 id は `duet-N`、問題の `source.by = "duet"`)。
  ほかの予定・ノート・カードは変えない。ノートやカードの中身を変えるのは、控えと「元に戻す」がある `app_do`。
- 予定は毎朝作り直されるので、足した項目は kv `duet:agendaAdds:{日付}` にも置き、
  `agenda_job.py` が予定を書く直前に `merge_duet_items()` で入れ直す(`with_duet_items`)。
- 問題は `kind=daily`、id は `{日付}_duet_{N}`。アプリで開くと問題ノートになり、いつもの採点(`grade_job.py`)に回る。
  外せるのは、まだ手をつけていない(status=new)ものだけ。外すのは `deleted=true`(消さない)。
- 1日の書き込みは 40 件まで(`NOTES_CONNECTOR_WRITE_LIMIT`)。書いたことは `~/printnote-ai/notes-connector.log` に1行ずつ。

## 家のサーバーに入れる手順(本人の OK のあとで)

1. 変える前に控えを取る: `~/printnote-ai/agenda_job.py`、`~/secretary/` の MCP のファイル。
2. `notes_connector.py` を `~/printnote-ai/` に置く。`agenda_job.py` には `with_duet_items` の差分だけを当てる
   (サーバーの agenda_job.py はリポジトリより新しい可能性があるので、ファイルごと置き換えない)。
3. 予定 `agenda:` を書くほかの仕事(夜間の `brief_job.py` など)にも、書く直前に同じ入れ直しを足す。
   `grep -rn 'agenda:' ~/printnote-ai ~/secretary` で探す。
4. 秘書の MCP(`~/secretary/mcp_http.py`・`voice_tools.py`、stdio の `mcp_server.py`)に、
   `TOOLS` の各項目を道具として登録し、呼ばれたら `notes_connector.call(name, args)` を返す。
   `sys.path` に `~/printnote-ai` を足す。登録の書き方は既存の `app_do` に合わせる。
5. `python3 ~/printnote-ai/notes_connector.py notes_search '{"limit":3}'` で読めるか試す。
6. `systemctl --user restart secretary-mcp-http`。claude.ai のコネクタは道具の一覧を読み直す
   (出てこなければコネクタをつなぎ直す)。

## 試験

```bash
cd server/ai-bridge && python3 -m unittest test_notes_connector
```
