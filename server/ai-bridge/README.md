# プリントノート AI中継(ai-bridge)

アプリの「暗記マーカーの提案」を、サーバーにログイン済みの Claude Code(サブスクリプション)で処理する。
Python 標準ライブラリだけで動き、追加のインストールは不要。

## 仕組み

1. iPad がページの文字を読み取り(Vision)、行ごとの文字列と位置を作る
2. ページ画像と文字の一覧を `POST /ai/marker-suggestions` に送る(合言葉つき)
3. `bridge.py` が `claude -p` を呼び、「どの行のどの文字列を隠すか」を JSON で受け取る
4. アプリは返ってきた文字列を、自分で読み取った1文字ごとの位置に合わせて枠を出す

claude はツールを使えない設定で、空の一時フォルダの中で動く。同時実行は1つまで。

## 設置(サーバー上、claude にログインしているユーザーで)

```bash
mkdir -p ~/printnote-ai ~/.config/systemd/user
cp bridge.py ~/printnote-ai/
cp printnote-ai.env.example ~/.config/printnote-ai.env
chmod 600 ~/.config/printnote-ai.env
# printnote-ai.env を編集: AI_BRIDGE_TOKEN(openssl rand -hex 24 で作る)と CLAUDE_BIN(which claude)
cp printnote-ai.service ~/.config/systemd/user/
systemctl --user daemon-reload
systemctl --user enable --now printnote-ai
loginctl enable-linger "$USER"   # ログアウト後も動かし続ける
```

Caddy には `../Caddyfile.snippet` の `handle /ai/*` ブロックを追加する(バックアップ → `caddy validate` → reload)。

## 動作確認

```bash
curl -s http://127.0.0.1:8091/ai/health
```

画像つきの実験(合言葉は環境変数から読む):

```bash
set -a; . ~/.config/printnote-ai.env; set +a
python3 - <<'PY'
import base64, json, os, urllib.request
# 任意の小さな画像で試す
img = base64.b64encode(open("/usr/share/pixmaps/debian-logo.png","rb").read()).decode()
body = json.dumps({"image": img, "mediaType": "image/png", "lines": [
  {"id": 0, "text": "1192年 源頼朝が征夷大将軍に任命される", "box": [0.1,0.1,0.6,0.03]}]}).encode()
req = urllib.request.Request("http://127.0.0.1:8091/ai/marker-suggestions", body,
  {"Authorization": "Bearer " + os.environ["AI_BRIDGE_TOKEN"], "Content-Type": "application/json"})
print(urllib.request.urlopen(req, timeout=300).read().decode())
PY
```

`claude failed` で画像の受け渡しに失敗する場合は、`CLAUDE_IMAGE_MODE=file` にして再起動する。

ログ: `journalctl --user -u printnote-ai -f`
