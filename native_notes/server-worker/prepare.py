#!/usr/bin/env python3
"""アプリのソースから、画面を使わないファイルだけを Build/ に集める(家のサーバー用の実行ファイルのもと)。

同期(Sync/)と命令(Secretary/)の決まりを二重に書かないため、アプリと同じファイルをそのまま使う。
Linux に無いもの(画像の読み込み・PDF・画面)の所だけを、小さな代わりに置き換える。
置き換える場所が見つからない時は止まる(アプリが変わったのに、気づかず古い代わりを使わないように)。

使い方: python3 prepare.py  →  swift build -c release
"""
import os
import re
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.join(os.path.dirname(HERE), "NotesApp")
OUT = os.path.join(HERE, "Build", "PrintNoteNotes")
TESTS = os.path.join(HERE, "Build", "AppTests")

FILES = """
Model/DocumentStore Model/FoldingSticky Model/ImageNote Model/ImageStore Model/InkModel Model/MarkerSticker Model/NoteJSON
Model/NoteSearch Model/PageBoard Model/PageLayers Model/PageOperations Model/PageTemplate Model/RecognitionLanguage
Model/TextNote
Sync/DocCRDT Sync/HLC Sync/HomeSyncAPI Sync/HomeSyncEngine Sync/HomeSyncStorage Sync/NoteFileCoordinator Sync/SyncJSON
Secretary/SecretaryActionCenter Secretary/SecretaryActionSupport Secretary/SecretaryActions Secretary/SecretaryAutoRun
Secretary/SecretaryBatchAction Secretary/SecretaryJSON Secretary/SecretaryModels Secretary/SecretaryMoreActions
Secretary/SecretaryMoreSnapshots Secretary/SecretaryNoteRepository Secretary/SecretaryPageImage
Secretary/SecretaryPDFTocActions Secretary/SecretaryReadActions Secretary/SecretaryResources Secretary/SecretarySnapshots
Secretary/SecretaryStandardActions Secretary/SecretaryTransport
History/NoteHistoryStore Windows/OpenNoteRegistry
Agenda/AgendaModels Agenda/AgendaService Agenda/AgendaSupport Agenda/StudyGoals
Cards/AnswerJudge Cards/CardModels Cards/CardProgress Cards/CardStore Cards/CardTestRange Cards/FSRS
Cards/ManabiDeckFormat Cards/NoteVocabulary Cards/ReviewPace Cards/StudyLog Cards/TypedAnswer
Library/FolderStore Library/FolderTree Library/LibraryFileEditor
Recording/NoteRecording Recording/RecordingInsight Recording/RecordingStore
TOC/TocBuilder TOC/TocModel TOC/TocRules
Import/FlutterNoteImporter
Activity/ActivityEntry Activity/ActivityLog Activity/ActivityReport Activity/ActivityInk Secretary/SecretaryActivity Secretary/SecretaryLookupActions
""".split()

APP_TESTS = "HomeSyncEngineTests HomeSyncFirstPullTests HomeSyncHLCTests HomeSyncOpenNoteTests DocCRDTTests SecretaryLockPresenceTests".split()


def read(rel):
    with open(os.path.join(APP, rel), encoding="utf-8") as f:
        return f.read()


def block(text, start):
    """start から始まる宣言の、{ } が閉じる所までの範囲。"""
    i = text.find(start)
    if i < 0:
        sys.exit(f"見つかりません: {start}（アプリが変わったので prepare.py を直してください）")
    depth = 0
    for j in range(text.index("{", i + len(start.rstrip("{"))), len(text)):
        depth += (text[j] == "{") - (text[j] == "}")
        if depth == 0:
            return i, j + 1
    sys.exit(f"閉じかっこがありません: {start}")


def cut(text, start, new=""):
    i, j = block(text, start)
    return text[:i] + new + text[j:]


def swap(text, old, new):
    if old not in text:
        sys.exit(f"見つかりません: {old}（アプリが変わったので prepare.py を直してください）")
    return text.replace(old, new)


def patched(rel, t):
    t = re.sub(r"(?m)^import (ImageIO|UniformTypeIdentifiers|os|OSLog|UIKit|CryptoKit|Security|PDFKit|CoreGraphics)\n", "", t)
    if rel == "Model/ImageStore":
        t = cut(t, "nonisolated static func importImage", "// importImage は Worker/ServerImages.swift")
        t = cut(t, "nonisolated static func loadThumbnail")
        t = cut(t, "private nonisolated static func thumbnail")
    if rel == "Model/PageTemplate":
        t = cut(t, "enum PageTemplateRenderer", "// PageTemplateRenderer は Worker/ServerImages.swift")
        t = cut(t, "enum PageBackgroundImage")
    if rel == "Secretary/SecretaryResources":
        t = cut(t, "static func app()", "static func app() -> SecretaryResources { SecretaryResources() }")
    if rel == "Secretary/SecretaryActions":
        # アプリの命令の表(全部入り)は使わない。サーバーの表は NoteWorker.registry。
        t = cut(t, "static func standard()", "static func standard() -> SecretaryActionRegistry { SecretaryActionRegistry(definitions: [], handlers: [:]) }")
    if rel == "Secretary/SecretaryActionCenter":
        t = swap(t, "ProcessInfo.processInfo.isLowPowerModeEnabled", "false")
    if rel == "Sync/HomeSyncEngine":
        # 送るノートを、サーバーの係が自分で選べるように(ふつうの送信は、待っているノートを全部送る)。
        t = swap(t, "    private var pushQueue: [String]", "    var pushQueue: [String]")
        t = swap(t, "    private func push(_ noteID: String) async throws {", "    func push(_ noteID: String) async throws {")
        t = swap(t, "    private func persistQueue() {", "    func persistQueue() {")
    if rel == "Sync/SyncJSON":
        # 中身は同じで、速い読み書きに替える(Linux の JSONDecoder は、大きなノートで何十倍も遅い)。
        t = cut(t, "static func decode(_ data: Data)", "static func decode(_ data: Data) -> JSONValue? { FastJSON.decode(data) }")
        t = cut(t, "static func encode(_ value: JSONValue)", "static func encode(_ value: JSONValue) -> Data { FastJSON.encode(value) }")
    if rel == "Secretary/SecretaryJSON":
        t = cut(t, "var canonicalData: Data", "var canonicalData: Data { FastJSON.encode(SecretaryJSONBridge.value(self)) }")
        t = cut(t, "static func parse(_ data: Data)",
                "static func parse(_ data: Data) -> SecretaryJSON? { FastJSON.decode(data).map { SecretaryJSONBridge.secretary($0) } }")
    if rel == "Secretary/SecretaryTransport":
        i = t.index("// MARK: - 家のサーバーの kv")
        t = "import Foundation\n" + t[t.index("/// kv の1行"):i]
        t = cut(t, "enum SecretaryTransportError",
                "enum SecretaryTransportError: Error, Equatable { case notConfigured, badResponse(Int, String), invalidData }")
    return t


def pieces():
    out = ["import Foundation"]
    for rel, start in [
        ("PDF/PDFPageImporter.swift", "struct PDFPageSize"), ("PDF/PDFPageImporter.swift", "enum NotePageGeometry"),
        ("PDF/PDFPageImporter.swift", "enum NotePageSource"), ("PDF/PDFPageImporter.swift", "struct PDFNotePage:"),
        ("PDF/PDFPageImporter.swift", "enum PDFNotePageMapping"), ("PDF/PDFPageBackgrounds.swift", "enum PDFPageMapFile"),
        ("Cards/WeakPoints.swift", "enum NoteJSONBridge"), ("Pens/StrokeShapeRecognizer.swift", "enum StrokeShapeKind"),
        ("Pens/StrokeShapeRecognizer.swift", "enum StrokeShapeGeometry"),
    ]:
        t = read(rel)
        i, j = block(t, start)
        out.append(t[i:j])
    q = read("EditorTools/QuestionMarkers.swift")
    out.append(q[q.index("struct QuestionMarker:"):q.index("enum QuestionMarkerGeometry")])
    return "\n\n".join(out) + "\n"


def put(folder, name, text, seen):
    seen.add(name)
    path = os.path.join(folder, name)
    if os.path.exists(path):
        with open(path, encoding="utf-8") as f:
            if f.read() == text:
                return
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)


def main():
    os.makedirs(OUT, exist_ok=True)
    os.makedirs(TESTS, exist_ok=True)
    seen = set()
    for rel in FILES:
        put(OUT, os.path.basename(rel) + ".swift", "import CoreShims\n" + patched(rel, read(rel + ".swift")), seen)
    put(OUT, "AppPieces.swift", "import CoreShims\n" + pieces(), seen)
    for name in sorted(os.listdir(os.path.join(HERE, "Worker"))):
        with open(os.path.join(HERE, "Worker", name), encoding="utf-8") as f:
            put(OUT, name, f.read(), seen)
    for name in os.listdir(OUT):
        if name not in seen:
            os.remove(os.path.join(OUT, name))
    # アプリの試験のうち、画面の要らないものも、同じ部品に対して動かす。
    kept = set()
    for name in APP_TESTS:
        path = os.path.join(os.path.dirname(HERE), "Tests", name + ".swift")
        with open(path, encoding="utf-8") as f:
            t = patched("", f.read())
            if name == "HomeSyncEngineTests":
                t = cut(t, "@MainActor\n    func testCardBridgeCollectsPendingKvAndAppliesReceivedOnes")  # 単語帳は係に無い
            put(TESTS, name + ".swift", "import CoreShims\n" + t, kept)
    for name in os.listdir(TESTS):
        if name not in kept:
            os.remove(os.path.join(TESTS, name))
    print(f"{len(seen)} 個のファイルを {os.path.relpath(OUT, HERE)} に集めました")


if __name__ == "__main__":
    main()
