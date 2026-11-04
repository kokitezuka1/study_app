# サーバー側のコードの置き場所

サーバーのコードは、このリポジトリではなく家のサーバー(inspiron-nas)の git が正本です(2026-11-04 から)。

| サーバー | Macでの作業用の写し | 中身 |
|---|---|---|
| `~/printnote-ai` | `~/dev/home-server/printnote-ai` | 予定づくり・カード・採点・家庭教師・AI中継など |
| `~/printnote-server-src` | `~/dev/home-server/printnote-server-src` | 同期サーバー(PocketBase)の設計・Caddy の元 |

- Macで直したら、写しで commit して `git push` すると、サーバーの作業ツリーにそのまま反映される(`receive.denyCurrentBranch=updateInstead`)。
- サーバーで直接直したら、サーバーで commit してから、Macの写しで `git pull`。
- どのリポジトリもリモートは家のサーバーだけ。私的な内容(プロンプトなど)を含むので、GitHub などには送らない。
- 全体の見取り図: サーバーの `~/server-hub/SYSTEM-MAP.md`、作業一覧: `~/server-hub/WORKBOARD.md`。
