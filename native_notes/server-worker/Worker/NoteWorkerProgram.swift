import CoreShims
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

/// 実行ファイルの入口。設定は環境変数で受け取る（合言葉を引数に出さない）。
///
/// - NOTE_WORKER_URL     同期サーバー（既定 http://127.0.0.1:8090）
/// - NOTE_WORKER_KEY     同期の合言葉
/// - NOTE_WORKER_DIR     写し・控えの置き場所
/// - NOTE_WORKER_SOCKET  命令を受ける口（UNIX ソケット。本人だけが読み書きできる）
/// - NOTE_WORKER_HELPER  絵の助手（python3 と note_render.py を空白で区切って）
///
/// `serve`: ずっと動いて命令を受ける。`once`: 標準入力の命令（1行に1つの JSON）を順に動かして終わる（試験・手で確かめる用）。
public enum NoteWorkerProgram {
    @MainActor
    public static func main() async {
        signal(SIGPIPE, SIG_IGN)
        let env = ProcessInfo.processInfo.environment
        let mode = CommandLine.arguments.dropFirst().first ?? "serve"
        guard let key = env["NOTE_WORKER_KEY"], !key.isEmpty, let directory = env["NOTE_WORKER_DIR"], !directory.isEmpty,
              let url = URL(string: env["NOTE_WORKER_URL"] ?? "http://127.0.0.1:8090") else {
            log("NOTE_WORKER_KEY と NOTE_WORKER_DIR が要ります")
            exit(2)
        }
        umask(0o077)
        if let helper = env["NOTE_WORKER_HELPER"], !helper.isEmpty {
            ServerHelper.shared = ServerHelper(command: helper.split(separator: " ").map(String.init))
        }
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        guard holdLock(folder) else {
            log("もう1つ動いているので終わります")
            exit(3)
        }
        let worker: NoteWorker
        do {
            worker = try NoteWorker(api: HomeSyncClient(transport: LocalHTTPTransport(base: url), key: key),
                                    settings: NoteWorker.Settings(directory: folder))
        } catch {
            log("始められませんでした: \(error)")
            exit(1)
        }
        if mode == "once" {
            await worker.refresh()
            await worker.recover()
            while let line = readLine() {
                FileHandle.standardOutput.write(await answer(Data(line.utf8), worker).canonicalData + Data("\n".utf8))
            }
            return
        }
        guard let socket = env["NOTE_WORKER_SOCKET"], !socket.isEmpty else {
            log("NOTE_WORKER_SOCKET が要ります")
            exit(2)
        }
        guard let listener = LineSocket(path: socket) else {
            log("命令を受ける口を開けませんでした")
            exit(1)
        }
        listener.start { data in await answer(data, worker) }
        log("始めました")
        var first = true
        while !Task.isCancelled {
            let ok = await worker.refresh()
            if first, ok {
                first = false
                await worker.recover()
                log("写しがそろいました（ノート \(worker.local.documentIDs().count) 冊）")
            }
            try? await Task.sleep(nanoseconds: UInt64((ok ? (worker.isWatchful ? 2 : 10) : 30) * 1_000_000_000))
        }
    }

    /// 命令1つ `{"id", "action", "args"}` の答え。
    @MainActor
    static func answer(_ data: Data, _ worker: NoteWorker) async -> SecretaryJSON {
        guard let ask = SecretaryJSON.parse(data)?.object, let id = ask["id"]?.string, !id.isEmpty, let action = ask["action"]?.string else {
            return ["handled": false, "reason": "命令の形が違います"]
        }
        if action == "ping" {
            return ["handled": true, "result": ["ready": .bool(worker.isReady), "notes": .number(Double(worker.local.documentIDs().count))]]
        }
        let start = Date()
        let answer = await worker.run(id: id, action: action, args: ask["args"]?.object ?? [:])
        // 記録には、命令の名前と時間だけを残す（書いた文・題は残さない）。
        log("\(action) \(answer.handled ? answer.result["state"]?.string ?? "?" : "端末へ") \(Int(Date().timeIntervalSince(start) * 1000))ms")
        return answer.json
    }

    nonisolated static func log(_ text: String) {
        FileHandle.standardError.write(Data("\(SecretaryTime.jstISO(Date())) \(text)\n".utf8))
    }

    /// 同じ写しを2つの係が書かないように、鍵のファイルを持ち続ける。
    private static func holdLock(_ folder: URL) -> Bool {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fd = open(folder.appendingPathComponent("worker.lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        return fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) == 0
    }
}

/// 1行の JSON を受けて、1行の JSON を返すだけの UNIX ソケット。
final class LineSocket: @unchecked Sendable {
    private let fd: Int32
    static let maxRequest = 12 * 1024 * 1024

    init?(path: String) {
        unlink(path)
        #if canImport(Glibc)
        fd = socket(AF_UNIX, Int32(SOCK_STREAM.rawValue), 0)
        #else
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        #endif
        guard fd >= 0 else { return nil }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 16) == 0 else { return nil }
    }

    func start(_ handler: @escaping @Sendable (Data) async -> SecretaryJSON) {
        let fd = self.fd
        Thread.detachNewThread {
            while true {
                let client = accept(fd, nil, nil)
                guard client >= 0 else {
                    if errno == EINTR || errno == ECONNABORTED { continue }
                    usleep(100_000)
                    continue
                }
                Thread.detachNewThread {
                    guard let data = Self.readLine(client) else {
                        close(client)
                        return
                    }
                    Task {
                        var out = await handler(data).canonicalData
                        out.append(0x0A)
                        let bytes = out
                        Thread.detachNewThread {
                            Self.writeAll(client, bytes)
                            close(client)
                        }
                    }
                }
            }
        }
    }

    private static func readLine(_ fd: Int32) -> Data? {
        var limit = timeval(tv_sec: 30, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 65_536)
        while data.count < maxRequest {
            let n = read(fd, &buffer, buffer.count)
            guard n > 0 else { return nil }
            data.append(contentsOf: buffer[0..<n])
            if buffer[n - 1] == 0x0A { return data }
        }
        return nil
    }

    private static func writeAll(_ fd: Int32, _ data: Data) {
        data.withUnsafeBytes { raw in
            var sent = 0
            while sent < raw.count {
                let n = write(fd, raw.baseAddress! + sent, raw.count - sent)
                guard n > 0 else { return }
                sent += n
            }
        }
    }
}
