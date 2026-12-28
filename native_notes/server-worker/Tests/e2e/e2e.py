#!/usr/bin/env python3
"""本物の PocketBase（作り物のデータ）と note-worker をつないだ、通しの試験。

使い方: e2e.py POCKETBASE NOTE_WORKER [作業フォルダ]
空の場所に試験用の PocketBase を立てるだけで、家のサーバーの本物のデータには触らない。
"""

import concurrent.futures
import hashlib
import json
import os
import random
import shutil
import socket
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
PORT = 18090
KEY = "test-only"
MIGRATION = """
migrate((app) => {
  const rule = "@request.headers.x_printnote_key = '%s'";
  const text = (name) => ({ type: "text", name });
  const json = (name) => ({ type: "json", name, maxSize: 60000000 });
  const common = [
    { type: "number", name: "edited" }, { type: "bool", name: "deleted" }, text("device"),
    { type: "autodate", name: "created", onCreate: true }, { type: "autodate", name: "updated", onCreate: true, onUpdate: true },
  ];
  const make = (name, fields) => app.save(new Collection({
    type: "base", name, listRule: rule, viewRule: rule, createRule: rule, updateRule: rule, deleteRule: rule,
    fields: [...fields, ...common], indexes: ["CREATE INDEX idx_" + name + "_u ON " + name + " (updated, id)"],
  }));
  make("notes", [text("note_id"), json("meta")]);
  make("pages", [text("note_id"), text("page_id"), json("data")]);
  make("kv", [text("key"), json("data")]);
  make("blobs", [text("key"), { type: "file", name: "file", maxSelect: 1, maxSize: 400000000 }]);
});
""" % KEY


def rid(kind, key):
    return hashlib.sha1(f"{kind}:{key}".encode()).hexdigest()[:15]


def call(method, path, body=None, headers=None, raw=False):
    data = body if isinstance(body, bytes) else None if body is None else json.dumps(body).encode()
    h = {"X-Printnote-Key": KEY, "Content-Type": "application/json", **(headers or {})}
    try:
        with urllib.request.urlopen(urllib.request.Request(f"http://127.0.0.1:{PORT}{path}", data, h, method=method), timeout=60) as r:
            out = r.read()
            return out if raw else json.loads(out or b"null")
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return None
        raise RuntimeError(f"{method} {path}: {e.code} {e.read()[:300]}") from None


def put(collection, kind, key, row):
    call("POST", f"/api/collections/{collection}/records", {"id": rid(kind, key), "deleted": False, "device": "ipad", "edited": 1798000000000, **row})


def get(collection, kind, key):
    return call("GET", f"/api/collections/{collection}/records/{rid(kind, key)}")


def blob(key, data):
    boundary = "x-test-boundary"
    parts = b"".join(f'--{boundary}\r\nContent-Disposition: form-data; name="{n}"\r\n\r\n{v}\r\n'.encode() for n, v in (("id", rid("b", key)), ("key", key)))
    parts += f'--{boundary}\r\nContent-Disposition: form-data; name="file"; filename="f.bin"\r\nContent-Type: application/octet-stream\r\n\r\n'.encode() + data
    parts += f"\r\n--{boundary}--\r\n".encode()
    call("POST", "/api/collections/blobs/records", parts, {"Content-Type": f"multipart/form-data; boundary={boundary}"})


def stroke(i, rng, points=60):
    x, y, pts = rng.uniform(50, 1000), rng.uniform(50, 1500), []
    for _ in range(points):
        x, y = x + rng.uniform(-4, 6), y + rng.uniform(-4, 4)
        pts += [round(x, 2), round(y, 2)]
    curve = [round(rng.uniform(0.3, 1), 3) for _ in range(points)]
    return {"id": i, "color": 0xFF202124, "width": 3, "pts": pts, "prs": curve, "ws": curve, "v": "1797000000000-0000-ipad", "z": 1000}


def note(note_id, title, count, strokes, rng):
    """1冊ぶんの行（作り物）。"""
    v, rows, order = "1797000000000-0000-ipad", [], []
    for n in range(count):
        pid = f"{note_id}-p{n}"
        page = {"id": pid, "w": 1200, "h": 1600, "img": "", "strokes": [stroke(f"{pid}-s{s}", rng) for s in range(strokes)],
                "stickers": [], "textNotes": [], "imageNotes": [], "questions": [], "v": v, "z": (n + 1) * 1000, "crdt": 1}
        rows.append(("pages", "p", pid, {"note_id": note_id, "page_id": pid, "data": page}))
        order.append(pid)
    meta = {"id": note_id, "title": title, "subject": "", "created": "2026-12-01T00:00:00.000Z", "updated": "2026-12-20T00:00:00.000Z",
            "pageIds": order, "mv": {"title": v}, "crdt": 1}
    rows.append(("notes", "n", note_id, {"note_id": note_id, "meta": meta}))
    return rows


def main():
    pocketbase, worker = (os.path.abspath(p) for p in sys.argv[1:3])
    folder = os.path.abspath(sys.argv[3]) if len(sys.argv) > 3 else tempfile.mkdtemp(prefix="nw-e2e-")
    big = int(os.environ.get("E2E_NOTES", "30")), int(os.environ.get("E2E_PAGES", "10")), int(os.environ.get("E2E_BOOK", "240"))
    os.makedirs(folder + "/mig", exist_ok=True)
    with open(folder + "/mig/1_test.js", "w") as f:
        f.write(MIGRATION)
    pb = subprocess.Popen([pocketbase, "serve", f"--http=127.0.0.1:{PORT}", f"--dir={folder}/pb", f"--migrationsDir={folder}/mig"],
                          stdout=open(folder + "/pb.log", "w"), stderr=subprocess.STDOUT)
    nw = None
    failed = []

    def check(name, ok, extra=""):
        print(("ok   " if ok else "NG   ") + name, extra)
        if not ok:
            failed.append(name)

    try:
        for _ in range(100):
            try:
                if call("GET", "/api/health"):
                    break
            except (OSError, RuntimeError):
                time.sleep(0.1)
        rng = random.Random(1)
        rows = note("n1", "見本のノート", 3, 4, rng)
        for i in range(big[0]):
            rows += note(f"m{i}", f"たくさん {i}", big[1], 25, rng)
        rows += note("book", "厚い本", big[2], 25, rng)
        with concurrent.futures.ThreadPoolExecutor(8) as pool:
            list(pool.map(lambda r: put(*r), rows))
        print(f"作り物: {big[0] + 2} 冊 {sum(r[0] == 'pages' for r in rows)} ページ")

        put("kv", "k", "secretary:presence:pad", {"key": "secretary:presence:pad", "data": {"name": "pad", "locked": ["m1"]}})
        path = folder + "/nw.sock"
        env = {**os.environ, "NOTE_WORKER_URL": f"http://127.0.0.1:{PORT}", "NOTE_WORKER_KEY": KEY, "NOTE_WORKER_DIR": folder + "/nw",
               "NOTE_WORKER_SOCKET": path, "NOTE_WORKER_HELPER": f"{sys.executable} {ROOT}/note_render.py"}
        nw = subprocess.Popen([worker, "serve"], env=env, stderr=open(folder + "/nw.log", "w"))
        start = time.time()

        def ask(action, args=None, cmd=None):
            ask.n += 1
            s = socket.socket(socket.AF_UNIX)
            s.settimeout(120)
            s.connect(path)
            s.sendall(json.dumps({"id": cmd or f"e{ask.n}", "action": action, "args": args or {}}).encode() + b"\n")
            out = b""
            while not out.endswith(b"\n"):
                part = s.recv(1 << 20)
                if not part:
                    break
                out += part
            s.close()
            return json.loads(out)
        ask.n = 0

        while time.time() - start < 300:
            try:
                r = ask("ping")["result"]
                if r["ready"] and r["notes"] == big[0] + 2:
                    break
            except OSError:
                pass
            time.sleep(0.2)
        print(f"最初の受信: {time.time() - start:.1f} 秒")

        def rss():
            with open(f"/proc/{nw.pid}/status") as f:
                return next(int(line.split()[1]) // 1024 for line in f if line.startswith("VmRSS"))

        def timed(name, action, args, want="done"):
            t = time.time()
            a = ask(action, args)
            ok = a["handled"] and a["result"]["state"] == want and (want != "done" or a["result"].get("synced", True))
            check(name, ok, f"{(time.time() - t) * 1000:.0f}ms" + ("" if ok else " " + json.dumps(a, ensure_ascii=False)[:400]))
            return a.get("result", {})

        print(f"メモリ {rss()} MB")
        r = timed("一覧", "notes_list", {})
        r = timed("読む", "note_read", {"note": "n1"})
        check("題が読める", "見本のノート" in json.dumps(r, ensure_ascii=False))
        timed("検索", "notes_search", {"query": "厚い"})
        r = timed("文字を足す", "text_add", {"note": "n1", "page": 1, "text": "光合成は葉緑体で起こる"})
        row = get("pages", "p", "n1-p0")["data"]
        check("サーバーの行に入った", [t["text"] for t in row["textNotes"]] == ["光合成は葉緑体で起こる"] and len(row["strokes"]) == 4 and row["crdt"] == 1)
        check("結果の行", get("kv", "k", f"secretary:appres:e{ask.n}")["data"]["state"] == "done")
        token = r["inverse"]["args"]["token"]
        check("控えの行", bool(get("kv", "k", f"secretary:appsnap:{token}")))

        # iPad の書き込みが後から届く（別のページと、同じページ）。
        row["strokes"].append({**stroke("mine", rng), "v": "1998000000000-0000-ipad", "z": 9000})
        call("PATCH", f"/api/collections/pages/records/{rid('p', 'n1-p0')}", {"data": row, "device": "ipad"})
        timed("戻す", "restore_snapshot", {"token": token})
        row = get("pages", "p", "n1-p0")["data"]
        check("戻しても、後の書き込みは残る", row["textNotes"] == [] and "mine" in [s["id"] for s in row["strokes"]])

        import io
        from PIL import Image
        out = io.BytesIO()
        Image.new("RGB", (1600, 900), "#88bbee").save(out, "JPEG")
        import base64
        r = timed("画像を貼る", "image_add", {"note": "n1", "page": 2, "data": base64.b64encode(out.getvalue()).decode()})
        images = get("pages", "p", "n1-p1")["data"]["imageNotes"]
        check("貼った画像がサーバーにある", len(images) == 1 and bool(get("blobs", "b", images[0]["imageKey"])))
        paper = Image.new("RGB", (600, 800), "white")
        pdf = io.BytesIO()
        paper.save(pdf, "PDF")
        blob("pdf/n1.pdf", pdf.getvalue())
        put("kv", "k", "pdfPages:n1", {"key": "pdfPages:n1", "data": {"pages": {"n1-p1": 0}}})
        r = timed("ページの絵", "page_image", {"note": "n1", "page": 2})
        keys = [r2["key"] for r2 in call("GET", "/api/collections/blobs/records?perPage=200")["items"] if r2["key"].startswith("duet-page/")]
        check("絵が置いてある", len(keys) == 1, str(r.get("summary", ""))[:80])
        if keys:
            rec = get("blobs", "b", keys[0])
            jpeg = call("GET", f"/api/files/{rec['collectionId']}/{rec['id']}/{rec['file']}", raw=True)
            open(folder + "/page.jpg", "wb").write(jpeg)
            print("    ", Image.open(io.BytesIO(jpeg)).size, len(jpeg) // 1024, "KB")
        timed("用紙つきのページを足す", "page_add", {"note": "n1", "paper": "grid"})
        timed("厚い本に足す", "text_add", {"note": "book", "page": big[2], "text": "最後のページ"})
        timed("厚い本をもう一度", "text_add", {"note": "book", "page": 1, "text": "最初のページ"})
        check("厚い本のほかのページは書かない", sum(p["device"] != "ipad" for p in call(
            "GET", "/api/collections/pages/records?perPage=500&filter=" + urllib.request.quote('note_id="book"'))["items"]) == 2)
        a = ask("note_read", {"note": "m1"})
        check("ロックしたノートは断る", not a["handled"] and "result" not in a, a.get("reason", ""))
        put("kv", "k", "secretary:presence:old", {"key": "secretary:presence:old", "data": {"name": "前の版"}})
        a = ask("notes_list")
        check("ロックの分からない端末があると、全部断る", not a["handled"], a.get("reason", ""))
        with open(folder + "/nw/locks.json", "w") as f:
            json.dump({"old": []}, f)
        check("聞いて書いた一覧で補える", ask("notes_list")["handled"])
        a = ask("page_delete", {"note": "n1", "page": 1})
        check("ページを消すのは端末へ", not a["handled"], a.get("reason", ""))
        check("サーバーに無いノートは端末へ", not ask("text_add", {"note": "無い", "text": "a"})["handled"])
        timed("無いページ", "text_add", {"note": "n1", "page": 99, "text": "a"}, want="failed")
        print(f"メモリ {rss()} MB")

        # 途中で止まって、立ち上げ直す。
        nw.kill()
        nw.wait()
        nw = subprocess.Popen([worker, "serve"], env=env, stderr=open(folder + "/nw2.log", "w"))
        for _ in range(100):
            try:
                if ask("ping")["result"]["ready"]:
                    break
            except OSError:
                time.sleep(0.1)
        timed("立ち上げ直した後", "text_add", {"note": "n1", "page": 1, "text": "再開"})
        with open(folder + "/nw.log") as f:
            check("記録に中身を残さない", "光合成" not in f.read())
    finally:
        for p in (nw, pb):
            if p:
                p.kill()
                p.wait()
        if len(sys.argv) <= 3:
            shutil.rmtree(folder, ignore_errors=True)
    print("すべて合格" if not failed else f"失敗 {len(failed)}: {failed}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
