#!/bin/bash
# 古文リーダー(学びのたね)の章段を、プリントノートのカード(kobun-reader)に作り直す。Macで動かす。
#   ./kobun_reader_sync.sh [授業中の章段id,...]   例: ./kobun_reader_sync.sh sarashina-kadode
set -euo pipefail
cd "$(dirname "$0")"
CURRENT=${1:-sarashina-kadode}
TMP=$(mktemp)
trap 'rm -f "$TMP"' EXIT
node kobun_reader_export.mjs > "$TMP"
scp -q "$TMP" inspiron-nas:printnote-ai/kobun-reader/reader.json
ssh inspiron-nas "cd ~/printnote-ai && set -a && . ./printnote-ai.env 2>/dev/null; set +a; python3 kobun_reader_deck.py --current $CURRENT"
