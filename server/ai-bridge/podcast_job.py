#!/usr/bin/env python3
"""ノートの内容から NotebookLM(Gemini Notebook)の音声概要(Podcast)を作る。

非公式ライブラリ notebooklm-py を使う(専用の仮想環境の python で実行する)。
ログイン情報は、事前に `notebooklm login` で作った storage_state.json を使う。

使い方:
  podcast_job.py --source FILE --title TITLE --out OUT.m4a --status STATUS.json
                 [--format deep_dive|brief|critique|debate]
                 [--length short|default|long] [--language ja]
                 [--instructions TEXT] [--keep-notebook]
"""

from __future__ import annotations

import argparse
import asyncio
import json
import time
from pathlib import Path

from notebooklm import AudioFormat, AudioLength, NotebookLMClient


def write_status(path: Path, **fields) -> None:
    fields["at"] = time.time()
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(fields, ensure_ascii=False))
    tmp.replace(path)


async def run(args) -> None:
    status = Path(args.status)
    content = Path(args.source).read_text()
    audio_format = {
        "deep_dive": AudioFormat.DEEP_DIVE,
        "brief": AudioFormat.BRIEF,
        "critique": AudioFormat.CRITIQUE,
        "debate": AudioFormat.DEBATE,
    }.get(args.format, AudioFormat.DEEP_DIVE)
    audio_length = {
        "short": AudioLength.SHORT,
        "default": AudioLength.DEFAULT,
        "long": AudioLength.LONG,
    }.get(args.length, AudioLength.DEFAULT)

    async with NotebookLMClient.from_storage() as client:
        write_status(status, state="running", stage="NotebookLMにノートを登録しています")
        notebook = await client.notebooks.create(f"プリントノート: {args.title}"[:100])
        try:
            await client.sources.add_text(
                notebook.id, args.title[:100], content, wait=True, wait_timeout=600
            )
            write_status(status, state="running",
                         stage="NotebookLMが音声概要を作っています(数分〜十数分)")
            task = await client.artifacts.generate_audio(
                notebook.id,
                language=args.language,
                instructions=args.instructions or None,
                audio_format=audio_format,
                audio_length=audio_length,
            )
            await client.artifacts.wait_for_completion(
                notebook.id, task.task_id, timeout=2400, max_interval=20
            )
            write_status(status, state="running", stage="音声を受け取っています")
            await client.artifacts.download_audio(notebook.id, args.out)
        finally:
            if not args.keep_notebook:
                try:
                    await client.notebooks.delete(notebook.id)
                except Exception:  # noqa: BLE001 - 片付けの失敗は結果に影響しない
                    pass
    write_status(status, state="done", stage="できあがりました")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--source", required=True)
    parser.add_argument("--title", required=True)
    parser.add_argument("--out", required=True)
    parser.add_argument("--status", required=True)
    parser.add_argument("--format", default="deep_dive")
    parser.add_argument("--length", default="default")
    parser.add_argument("--language", default="ja")
    parser.add_argument("--instructions", default="")
    parser.add_argument("--keep-notebook", action="store_true")
    args = parser.parse_args()
    try:
        asyncio.run(run(args))
    except Exception as error:  # noqa: BLE001 - 失敗理由をアプリへ伝える
        write_status(Path(args.status), state="error", stage="失敗しました",
                     error=f"{type(error).__name__}: {error}"[:500])
        raise SystemExit(1)


if __name__ == "__main__":
    main()
