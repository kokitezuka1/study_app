プリントノート(iPadアプリ)の「暗記マーカーの提案」を、このサーバーのClaude Code(サブスク)で処理する中継サービスを設置してください。
ファイルは ~/printnote-server-src/ai-bridge/ にあります(bridge.py, printnote-ai.service, printnote-ai.env.example, README.md)。Caddy用の設定は ~/printnote-server-src/Caddyfile.snippet です。

守ってほしいこと:
- パスワード・秘密鍵・トークン(AI_BRIDGE_TOKEN を含む)は画面に出力しない
- 変更前に、触るファイルのバックアップを取る(特に Caddyfile)
- Caddyの設定は反映前に必ず caddy validate で検証し、practice_app 用の既存ブロックは変更しない
- ufw・ルーター・WireGuardの設定は今回は変更しない
- 各段階の前に、何をするかを私に説明して確認を取ってから実行する

手順:
1. README.md と bridge.py を読み、内容を確認する。`which claude` と `claude --version` を調べる。
   `claude --help` で、bridge.py が使うオプション(-p, --model, --input-format stream-json, --output-format stream-json, --verbose, --max-turns, --disallowedTools, --strict-mcp-config)が使えるか確認し、使えないものがあれば報告する。
2. README.md の「設置」のとおりに配置する。
   - ~/.config/printnote-ai.env の AI_BRIDGE_TOKEN は `openssl rand -hex 24` で作り、画面には表示しない。chmod 600 にする。
   - CLAUDE_BIN は which claude の絶対パスにする。
   - systemd のユーザーサービスとして起動し、loginctl enable-linger を有効にする。
3. 動作確認:
   - `curl -s http://127.0.0.1:8091/ai/health` が {"ok": true ...} を返すこと
   - README.md の「画像つきの実験」を、サーバー上にある適当な画像(PNGかJPEG)で実行し、suggestions が JSON で返ること。
     失敗したらログ(journalctl --user -u printnote-ai)を見て原因を報告する。画像の受け渡しで失敗する場合は CLAUDE_IMAGE_MODE=file に切り替えて再試験する。
4. Caddy: 3212番のサイトブロックがまだ無ければ Caddyfile.snippet をそのまま追記する。すでにある場合(PocketBase用)は、snippet と同じ `handle /ai/*` ブロックと `handle { reverse_proxy 127.0.0.1:8090 ... }` の形に置き換える。
   Caddyがコンテナで動いている場合は、127.0.0.1:8091 に届くか(host network か)を確認し、届かない場合は方法を提案して私の確認を待つ。
   バックアップ → caddy validate → reload の順で反映し、`curl -s --cacert <Caddyのroot.crt> https://10.10.0.4:3212/ai/health` で確認する。
5. 最後に次を報告する(トークンの値は書かない):
   - サービスの状態、使っているモデル名、画像つき実験の結果(返ってきた候補の数と所要時間)
   - アプリに入れるURL(https://10.10.0.4:3212 と https://192.168.11.22:3212 のどちらが使えるか)
   - Caddyのroot.crtの場所
   - 合言葉をiPadへ安全に渡す方法の案(例: 私がサーバーの端末で `cat` して自分で入力する)
