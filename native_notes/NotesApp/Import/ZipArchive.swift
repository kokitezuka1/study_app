import Compression
import Foundation

/// 外の部品を使わない、小さな ZIP の読み書き（元データの zip のため）。
///
/// - 書く: 圧縮しない（stored）。ファイル名は UTF-8（日本語の題名も化けない）。少しずつファイルへ書くので、
///   本棚の全部でも1冊ずつしか手元に持たない。
/// - 読む: 圧縮しない（stored）と、ふつうの圧縮（deflate、今のアプリの zip はこちら）の両方。
///   deflate は iOS の Compression（COMPRESSION_ZLIB は生の deflate）でほどく。CRC32 で中身を確かめる。
/// - できないこと: ZIP64（1つ 4GB 以上・65535 個より多い）・暗号・複数に分けた zip・deflate 以外の圧縮。
enum ZipArchive {
    enum ZipError: Error, Equatable {
        /// zip の終わりの印が無い（zip ではない・壊れている）。
        case notAZip
        /// 中の記録が壊れている。
        case corrupted
        /// この読み方ではほどけない（ZIP64・暗号・知らない圧縮）。
        case unsupported(String)
        /// 中身が CRC32 と合わない。
        case checksumMismatch(String)
        /// 大きすぎる（4GB 以上・65535 個より多い）。
        case tooLarge
        /// 読む時の上限を超えた（大きすぎる・多すぎる・縮み方がおかしい）。
        case limitExceeded(String)
    }

    /// 読んだ中身の1つ。
    struct Entry: Equatable, Sendable {
        var name: String
        var data: Data
    }

    // MARK: CRC32

    private static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1
        }
        return c
    }

    /// ZIP と同じ CRC32（IEEE）。
    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        let table = crcTable
        data.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) in
            for byte in buffer {
                crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
            }
        }
        return crc ^ 0xFFFF_FFFF
    }

    // MARK: 書く

    /// 少しずつファイルへ書く ZIP。`add` を繰り返し、最後に `finish`。
    final class Writer {
        private struct Record {
            var name: Data
            var crc: UInt32
            var size: UInt32
            var offset: UInt32
        }

        private let handle: FileHandle
        private var offset: UInt64 = 0
        private var records: [Record] = []
        private var usedNames: Set<String> = []
        private let dosTime: UInt16
        private let dosDate: UInt16
        private var finished = false

        /// 書き出す先（無ければ作る。あれば空にする）。
        init(url: URL, date: Date = Date()) throws {
            FileManager.default.createFile(atPath: url.path, contents: nil)
            handle = try FileHandle(forWritingTo: url)
            try handle.truncate(atOffset: 0)
            let stamp = ZipArchive.dosDateTime(date)
            dosTime = stamp.time
            dosDate = stamp.date
        }

        deinit {
            if !finished { try? handle.close() }
        }

        /// 入れた数。
        var count: Int { records.count }

        /// 1つ入れる（同じ名前は2度入れない）。名前は「/」区切り。
        func add(name: String, data: Data) throws {
            guard !finished, !usedNames.contains(name) else { return }
            guard data.count < Int(UInt32.max), records.count < 65_535 else { throw ZipError.tooLarge }
            let nameData = Data(name.utf8)
            guard nameData.count <= Int(UInt16.max) else { throw ZipError.tooLarge }
            let headerOffset = offset
            guard headerOffset + UInt64(30 + nameData.count + data.count) < UInt64(UInt32.max) else { throw ZipError.tooLarge }
            let crc = ZipArchive.crc32(data)
            var header = Data()
            header.appendLE(UInt32(0x0403_4B50))
            header.appendLE(UInt16(20))          // 読むのに要る版（2.0）
            header.appendLE(UInt16(0x0800))      // 名前は UTF-8
            header.appendLE(UInt16(0))           // 圧縮しない
            header.appendLE(dosTime)
            header.appendLE(dosDate)
            header.appendLE(crc)
            header.appendLE(UInt32(data.count))  // 圧縮した大きさ
            header.appendLE(UInt32(data.count))  // 元の大きさ
            header.appendLE(UInt16(nameData.count))
            header.appendLE(UInt16(0))           // 追加の欄なし
            header.append(nameData)
            try handle.write(contentsOf: header)
            try handle.write(contentsOf: data)
            offset += UInt64(header.count + data.count)
            records.append(Record(name: nameData, crc: crc, size: UInt32(data.count), offset: UInt32(headerOffset)))
            usedNames.insert(name)
        }

        /// 目次と終わりの印を書いて閉じる。
        func finish() throws {
            guard !finished else { return }
            finished = true
            defer { try? handle.close() }
            let directoryOffset = offset
            var directory = Data()
            for record in records {
                directory.appendLE(UInt32(0x0201_4B50))
                directory.appendLE(UInt16(20))       // 作った版
                directory.appendLE(UInt16(20))       // 読むのに要る版
                directory.appendLE(UInt16(0x0800))
                directory.appendLE(UInt16(0))
                directory.appendLE(dosTime)
                directory.appendLE(dosDate)
                directory.appendLE(record.crc)
                directory.appendLE(record.size)
                directory.appendLE(record.size)
                directory.appendLE(UInt16(record.name.count))
                directory.appendLE(UInt16(0))        // 追加の欄
                directory.appendLE(UInt16(0))        // コメント
                directory.appendLE(UInt16(0))        // 始まりのディスク
                directory.appendLE(UInt16(0))        // 中の属性
                directory.appendLE(UInt32(0))        // 外の属性
                directory.appendLE(record.offset)
                directory.append(record.name)
            }
            guard directoryOffset + UInt64(directory.count) < UInt64(UInt32.max) else { throw ZipError.tooLarge }
            var end = Data()
            end.appendLE(UInt32(0x0605_4B50))
            end.appendLE(UInt16(0))
            end.appendLE(UInt16(0))
            end.appendLE(UInt16(records.count))
            end.appendLE(UInt16(records.count))
            end.appendLE(UInt32(directory.count))
            end.appendLE(UInt32(directoryOffset))
            end.appendLE(UInt16(0))
            try handle.write(contentsOf: directory)
            try handle.write(contentsOf: end)
            offset += UInt64(directory.count + end.count)
        }
    }

    /// まとめて書く（テスト・小さい zip 用）。
    static func write(_ entries: [Entry], to url: URL, date: Date = Date()) throws {
        let writer = try Writer(url: url, date: date)
        for entry in entries { try writer.add(name: entry.name, data: entry.data) }
        try writer.finish()
    }

    /// MS-DOS の日時（2秒きざみ。1980年より前は 1980/1/1）。
    static func dosDateTime(_ date: Date, calendar: Calendar = .current) -> (time: UInt16, date: UInt16) {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = c.year ?? 1980
        guard year >= 1980 else { return (0, UInt16(1 << 5 | 1)) }
        let time = ((c.hour ?? 0) << 11) | ((c.minute ?? 0) << 5) | ((c.second ?? 0) / 2)
        let day = (min(year - 1980, 127) << 9) | ((c.month ?? 1) << 5) | (c.day ?? 1)
        return (UInt16(truncatingIfNeeded: time), UInt16(truncatingIfNeeded: day))
    }

    // MARK: 読む

    /// 読む時の上限（壊れた・わざと作った zip で、メモリや空き容量を使い切らないため）。
    struct Limits: Equatable, Sendable {
        /// 1つの中身の元の大きさの上限（PDF の背景が大きくても入る 1GB）。
        var maxEntryBytes: Int = 1 << 30
        /// 全部の中身の元の大きさの合計の上限。
        var maxTotalBytes: Int = 4 << 30
        /// 中身の数の上限。
        var maxEntries: Int = 20_000
        /// 縮み方の上限（元の大きさ ÷ 縮めた大きさ）。1MB より大きい中身だけ見る（zip 爆弾よけ）。
        var maxRatio: Int = 1_000

        static let standard = Limits()
    }

    /// 目次の1行（中身はまだほどいていない）。
    struct Item: Equatable, Sendable {
        var name: String
        var method: UInt16
        var flags: UInt16
        var crc: UInt32
        var compressedSize: Int
        var size: Int
        var localOffset: Int
    }

    /// zip の目次だけを先に読み、中身は1つずつほどく（大きな zip でも、手元に持つのは1つ分だけ）。
    /// 中身の名前は、フォルダの外を指すもの（`..`・`/` で始まる・`\`）を `skippedNames` に分け、`items` に入れない。
    /// 同じ名前が2つあれば最初のものを使う。
    struct Reader: Sendable {
        let data: Data
        /// 読める中身（フォルダの印・危ない名前・Mac の `__MACOSX/` は入れない）。
        let items: [Item]
        /// 危ない名前で読み飛ばしたもの。
        let skippedNames: [String]
        private let byName: [String: Int]

        init(_ data: Data, limits: Limits = .standard) throws {
            self.data = data
            let bytes = ByteReader(data)
            guard data.count >= 22 else { throw ZipError.notAZip }
            // 終わりの印は、後ろからコメント（最大 65535）の分だけ探す。
            var endOffset: Int?
            var position = data.count - 22
            let lowest = max(0, data.count - 22 - 65_535)
            while position >= lowest {
                if bytes.u32(position) == 0x0605_4B50 {
                    endOffset = position
                    break
                }
                position -= 1
            }
            guard let end = endOffset else { throw ZipError.notAZip }
            let total = Int(bytes.u16(end + 10))
            let directorySize = Int(bytes.u32(end + 12))
            let directoryOffset = Int(bytes.u32(end + 16))
            if total == 0xFFFF || directoryOffset == 0xFFFF_FFFF || directorySize == 0xFFFF_FFFF {
                throw ZipError.unsupported("ZIP64")
            }
            guard directoryOffset + directorySize <= end else { throw ZipError.corrupted }
            guard total <= limits.maxEntries else { throw ZipError.limitExceeded("中身が多すぎます（\(total)個）") }

            var items: [Item] = []
            var skipped: [String] = []
            var byName: [String: Int] = [:]
            var totalBytes = 0
            var cursor = directoryOffset
            for _ in 0..<total {
                guard cursor + 46 <= data.count, bytes.u32(cursor) == 0x0201_4B50 else { throw ZipError.corrupted }
                let flags = bytes.u16(cursor + 8)
                let method = bytes.u16(cursor + 10)
                let crc = bytes.u32(cursor + 16)
                let compressedSize = Int(bytes.u32(cursor + 20))
                let size = Int(bytes.u32(cursor + 24))
                let nameLength = Int(bytes.u16(cursor + 28))
                let extraLength = Int(bytes.u16(cursor + 30))
                let commentLength = Int(bytes.u16(cursor + 32))
                let localOffset = Int(bytes.u32(cursor + 42))
                guard cursor + 46 + nameLength <= data.count else { throw ZipError.corrupted }
                let nameBytes = bytes.slice(cursor + 46, nameLength)
                let name = String(data: nameBytes, encoding: .utf8)
                    ?? String(data: nameBytes, encoding: .shiftJIS)
                    ?? String(decoding: nameBytes, as: UTF8.self)
                cursor += 46 + nameLength + extraLength + commentLength

                if name.hasSuffix("/") { continue }
                if compressedSize == 0xFFFF_FFFF || size == 0xFFFF_FFFF || localOffset == 0xFFFF_FFFF {
                    throw ZipError.unsupported("ZIP64")
                }
                guard ZipArchive.isSafeEntryName(name) else {
                    skipped.append(name)
                    continue
                }
                if name.hasPrefix("__MACOSX/") || byName[name] != nil { continue }
                guard size <= limits.maxEntryBytes else { throw ZipError.limitExceeded("大きすぎる中身があります（\(name)）") }
                totalBytes += size
                guard totalBytes <= limits.maxTotalBytes else { throw ZipError.limitExceeded("中身の合計が大きすぎます") }
                if size > 1 << 20, size / max(compressedSize, 1) > limits.maxRatio {
                    throw ZipError.limitExceeded("縮み方がおかしい中身があります（\(name)）")
                }
                byName[name] = items.count
                items.append(Item(name: name, method: method, flags: flags, crc: crc,
                                  compressedSize: compressedSize, size: size, localOffset: localOffset))
            }
            self.items = items
            self.skippedNames = skipped
            self.byName = byName
        }

        init(url: URL, limits: Limits = .standard) throws {
            try self.init(Data(contentsOf: url, options: .mappedIfSafe), limits: limits)
        }

        /// 名前で目次の行を探す。
        func item(named name: String) -> Item? {
            byName[name].map { items[$0] }
        }

        /// 1つほどく（CRC32 で確かめる）。
        func extract(_ item: Item) throws -> Data {
            let bytes = ByteReader(data)
            if item.flags & 0x0001 != 0 { throw ZipError.unsupported("暗号") }
            // 中身の始まり（ファイルごとの見出しの後ろ）。
            let offset = item.localOffset
            guard offset >= 0, offset + 30 <= data.count, bytes.u32(offset) == 0x0403_4B50 else { throw ZipError.corrupted }
            let start = offset + 30 + Int(bytes.u16(offset + 26)) + Int(bytes.u16(offset + 28))
            guard start + item.compressedSize <= data.count else { throw ZipError.corrupted }
            let stored = bytes.slice(start, item.compressedSize)
            let content: Data
            switch item.method {
            case 0:
                guard stored.count == item.size else { throw ZipError.corrupted }
                content = stored
            case 8:
                content = try ZipArchive.inflate(stored, size: item.size)
            default:
                throw ZipError.unsupported("圧縮の方式 \(item.method)")
            }
            guard ZipArchive.crc32(content) == item.crc else { throw ZipError.checksumMismatch(item.name) }
            return content
        }

        /// 名前でほどく（無ければ nil）。
        func data(named name: String) throws -> Data? {
            guard let item = item(named: name) else { return nil }
            return try extract(item)
        }
    }

    /// zip の中の名前が、フォルダの外を指さないか（zip-slip よけ。`..`・`.`・空の区切り・`/` で始まる・`\\`・NUL は不可）。
    /// 読み込みでは中身の名前をそのままファイルの場所に使わないが、念のため入口で落とす。
    static func isSafeEntryName(_ name: String) -> Bool {
        guard !name.isEmpty, !name.hasPrefix("/"), !name.contains("\\"), !name.contains("\u{0}") else { return false }
        let parts = name.split(separator: "/", omittingEmptySubsequences: false)
        for (index, part) in parts.enumerated() {
            if part == ".." || part == "." { return false }
            // 途中の空の区切り（a//b）は不可。最後の空（フォルダの印 a/）はよい。
            if part.isEmpty && index != parts.count - 1 { return false }
        }
        return true
    }

    /// zip の中身を全部読む（フォルダの印・危ない名前・`__MACOSX/` は飛ばす。テスト・小さい zip 用）。
    static func read(_ data: Data) throws -> [Entry] {
        let reader = try Reader(data)
        return try reader.items.map { Entry(name: $0.name, data: try reader.extract($0)) }
    }

    static func read(url: URL) throws -> [Entry] {
        try read(Data(contentsOf: url, options: .mappedIfSafe))
    }

    /// 生の deflate をほどく（大きさは目次に書いてある元の大きさ）。
    static func inflate(_ data: Data, size: Int) throws -> Data {
        if size == 0 { return Data() }
        var output = Data(count: size)
        let written = output.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) -> Int in
            data.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Int in
                guard let to = destination.bindMemory(to: UInt8.self).baseAddress,
                      let from = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(to, size, from, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written == size else { throw ZipError.corrupted }
        return output
    }

    /// 生の deflate で縮める（テストで今のアプリの zip を作るため）。縮められなければ nil。
    static func deflate(_ data: Data) -> Data? {
        guard !data.isEmpty else { return Data() }
        let capacity = data.count + 1024
        var output = Data(count: capacity)
        let written = output.withUnsafeMutableBytes { (destination: UnsafeMutableRawBufferPointer) -> Int in
            data.withUnsafeBytes { (source: UnsafeRawBufferPointer) -> Int in
                guard let to = destination.bindMemory(to: UInt8.self).baseAddress,
                      let from = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_encode_buffer(to, capacity, from, data.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard written > 0 else { return nil }
        return output.prefix(written)
    }
}

/// Data を、先頭からの位置で読む（Data の切れ端でも位置がずれないように）。
private struct ByteReader {
    let data: Data

    init(_ data: Data) {
        self.data = data
    }

    func u16(_ offset: Int) -> UInt16 {
        guard offset >= 0, offset + 2 <= data.count else { return 0 }
        let base = data.startIndex + offset
        return UInt16(data[base]) | UInt16(data[base + 1]) << 8
    }

    func u32(_ offset: Int) -> UInt32 {
        guard offset >= 0, offset + 4 <= data.count else { return 0 }
        let base = data.startIndex + offset
        return UInt32(data[base]) | UInt32(data[base + 1]) << 8 | UInt32(data[base + 2]) << 16 | UInt32(data[base + 3]) << 24
    }

    /// 切れ端を新しい Data にして返す（位置が 0 から始まる）。
    func slice(_ offset: Int, _ length: Int) -> Data {
        let base = data.startIndex + offset
        return Data(data[base..<(base + length)])
    }
}

private extension Data {
    mutating func appendLE(_ value: UInt16) {
        append(UInt8(value & 0xFF))
        append(UInt8(value >> 8))
    }

    mutating func appendLE(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
        append(UInt8((value >> 16) & 0xFF))
        append(UInt8(value >> 24))
    }
}
