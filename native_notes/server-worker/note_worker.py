#!/usr/bin/env python3
"""ノートの係(note-worker)を、秘書の app_do から使うための部品。

1. 使う側 — app_do が端末あての命令(kv `secretary:appcmd:<id>`)を書く前に、これを呼ぶ:

    result = note_worker.run(action, args, command_id)   # device を指定した命令では呼ばない
    if result is not None:
        ...                 # 済んだ。結果は appres と同じ形(kv にも書いてある)。appcmd は書かない
    else:
        ...                 # 今までどおり、端末あての命令を書く

   係が動いていない・まだ準備中・端末でしか出来ない命令のときは None。
   命令を渡した後に返事が来なかったときは、None ではなく失敗の結果を返す(同じ命令を端末でもう一度動かさないため)。

2. 動かす側 — `python3 note_worker.py serve`(systemd から)。
   同期サーバーの場所と合言葉は agenda_job.PocketBase が使っているものを読み、環境変数で note-worker に渡す。
"""

from __future__ import annotations

import json
import os
import socket
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
DATA = os.environ.get("NOTE_WORKER_DIR") or os.path.expanduser("~/note-worker-data")
SOCKET = os.environ.get("NOTE_WORKER_SOCKET") or os.path.join(DATA, "worker.sock")
OFF = os.path.join(DATA, "OFF")  # このファイルを置くと、すぐに全部が今までどおり(端末)に戻る
TIMEOUT = 90


def _ask(message: dict, path: str, timeout: float) -> tuple[bool, dict | None]:
    """(係に渡せたか, 返事)"""
    sent = False
    try:
        with socket.socket(socket.AF_UNIX) as s:
            s.settimeout(3)
            s.connect(path)
            s.settimeout(timeout)
            data = json.dumps(message, ensure_ascii=False).encode() + b"\n"
            sent = True
            s.sendall(data)
            out = bytearray()
            while not out.endswith(b"\n"):
                part = s.recv(1 << 20)
                if not part:
                    break
                out += part
        answer = json.loads(out.decode())
        return True, answer if isinstance(answer, dict) else None
    except (OSError, ValueError):
        return sent, None


def run(action: str, args: dict | None, command_id: str, path: str | None = None, timeout: float = TIMEOUT) -> dict | None:
    """命令を家のサーバーで動かす。端末に任せるものは None。"""
    if os.path.exists(OFF):
        return None
    sent, answer = _ask({"id": command_id, "action": action, "args": args or {}}, path or SOCKET, timeout)
    if answer is not None:
        result = answer.get("result")
        return result if answer.get("handled") is True and isinstance(result, dict) else None
    if not sent:
        return None
    return {"state": "failed", "ok": False, "device": "server", "error": "no answer",
            "summary": f"家のサーバーの係から返事がありません。動いたかどうかは app_result({command_id}) で確かめてください"}


def status(path: str | None = None) -> dict | None:
    """係の様子({ready, notes})。動いていなければ None。"""
    answer = _ask({"id": "ping", "action": "ping"}, path or SOCKET, 10)[1]
    return answer.get("result") if answer else None


def serve() -> None:
    sys.path[:0] = [HERE, os.path.expanduser("~/printnote-ai")]
    import agenda_job  # サーバーにあるもの

    pb = agenda_job.PocketBase()
    base = next((getattr(pb, n) for n in ("base", "url", "base_url") if getattr(pb, n, None)), "http://127.0.0.1:8090")
    key = next((getattr(pb, n) for n in ("key", "secret", "_key") if getattr(pb, n, None)), None)
    if not key:
        sys.exit("agenda_job.PocketBase から合言葉を読めませんでした。serve() の名前を合わせてください")
    os.makedirs(DATA, mode=0o700, exist_ok=True)
    env = {**os.environ, "NOTE_WORKER_URL": str(base), "NOTE_WORKER_KEY": str(key), "NOTE_WORKER_DIR": DATA, "NOTE_WORKER_SOCKET": SOCKET,
           "NOTE_WORKER_HELPER": f"{sys.executable} {os.path.join(HERE, 'note_render.py')}"}
    binary = os.path.join(HERE, "note-worker")
    os.execve(binary, [binary, "serve"], env)


if __name__ == "__main__":
    if sys.argv[1:] == ["serve"]:
        serve()
    elif sys.argv[1:] == ["status"]:
        print(json.dumps(status(), ensure_ascii=False))
    else:
        sys.exit("使い方: note_worker.py serve | status")
