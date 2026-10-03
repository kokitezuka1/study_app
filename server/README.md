# プリントノート 同期サーバー(PocketBase)

自宅のDell(Ubuntu)に置く、デバイス間同期用のサーバー。
WireGuard(VPN)とLANからだけ使い、インターネットには公開しない。

## 構成

- `Dockerfile` … PocketBase公式バイナリを、チェックサムを検証して使う
- `docker-compose.yml` … `127.0.0.1:8090` で常駐(外部へ直接は公開しない)
- `Caddyfile.snippet` … 既存のCaddyに追記するブロック(3212番でHTTPS、`tls internal`)
- `pb_migrations/` … データ構造と自動バックアップ設定
  - `1790950000_printnote_home_sync.js`: notes / pages / blobs / kv(合言葉ヘッダーで保護。`__PRINTNOTE_SYNC_KEY__` は設置時に置き換える)
  - `1791000000_printnote_assignments.js`: 学習支援の問題 assignments(ルールは notes のものを流用。契約は家のサーバーの `~/SERVER.md` 3.1)

## 設置手順(サーバー上)

```bash
mkdir -p ~/printnote-sync && cd ~/printnote-sync
# このフォルダの中身をコピーしてから:
cp .env.example .env   # PB_VERSION に最新安定版の番号を書く
docker compose up -d --build
```

1. 管理者アカウントを作る(パスワードは本人が入力する):
   `docker compose exec pocketbase /pb/pocketbase superuser create <メール> --dir=/pb/pb_data`
   を実行し、表示に従う。
2. 管理画面 `https://<サーバー>:3212/_/` で、`users` にアプリ用のユーザーを1件作る。
3. 既存の Caddyfile をバックアップしてから `Caddyfile.snippet` を末尾に追記し、
   `caddy validate` → `caddy reload` で反映する。
4. 動作確認: `curl --cacert root.crt https://10.10.0.4:3212/api/health`

## 端末側

Caddyの内部ルート証明書(`root.crt`)を、iPad・iPhone・Macに一度だけインストールして信頼する。
アプリの同期設定に、サーバーのURL(`https://10.10.0.4:3212`)とアカウントを入力する。

## バックアップ

- PocketBaseが毎日3:00に `pb_data/backups/` へ自動バックアップし、7世代残す。
- 復元は管理画面の「Settings > Backups」から行う。
