// swift-tools-version:6.0
import PackageDescription

// 家のサーバー（Linux）でノートを読み書きする実行ファイル。先に prepare.py で Build/ を作る。
let package = Package(name: "note-worker", targets: [
    .target(name: "CoreShims", path: "Shims/CoreShims"),
    .target(name: "PrintNoteNotes", dependencies: ["CoreShims"], path: "Build/PrintNoteNotes"),
    .executableTarget(name: "note-worker", dependencies: ["PrintNoteNotes"], path: "Main"),
    .testTarget(name: "WorkerTests", dependencies: ["PrintNoteNotes"], path: "Tests/WorkerTests"),
    // アプリの試験（同期・命令）を、Linux でも同じ部品に対して動かす。
    .testTarget(name: "AppTests", dependencies: ["PrintNoteNotes"], path: "Build/AppTests"),
])
