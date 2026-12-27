@_exported import Foundation

// iPad のアプリのソースを Linux で組み立てるための、小さな代わり。
// 画面・PDF・画像の読み込みは家のサーバーでは使わない（PDF を読む命令は、サーバーでは受けない）。

// MARK: CryptoKit の代わり（SHA-1 と SHA-256。行の id は SHA-1 から決まるので、本物と同じ値が要る）

public enum Insecure {
    public enum SHA1 {
        public static func hash(data: Data) -> [UInt8] {
            var h: [UInt32] = [0x6745_2301, 0xEFCD_AB89, 0x98BA_DCFE, 0x1032_5476, 0xC3D2_E1F0]
            for block in paddedBlocks(data) {
                var w = block
                w.reserveCapacity(80)
                for i in 16..<80 { w.append(rotl(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1)) }
                var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4]
                for i in 0..<80 {
                    let f: UInt32, k: UInt32
                    switch i {
                    case 0..<20: (f, k) = ((b & c) | (~b & d), 0x5A82_7999)
                    case 20..<40: (f, k) = (b ^ c ^ d, 0x6ED9_EBA1)
                    case 40..<60: (f, k) = ((b & c) | (b & d) | (c & d), 0x8F1B_BCDC)
                    default: (f, k) = (b ^ c ^ d, 0xCA62_C1D6)
                    }
                    let t = rotl(a, 5) &+ f &+ e &+ k &+ w[i]
                    (e, d, c, b, a) = (d, c, rotl(b, 30), a, t)
                }
                h[0] &+= a; h[1] &+= b; h[2] &+= c; h[3] &+= d; h[4] &+= e
            }
            return bytes(h)
        }
    }
}

public enum SHA256 {
    private static let k: [UInt32] = {
        // 素数の立方根の小数部から作る（表を書き写さない）。
        var primes: [Int] = [], n = 2
        while primes.count < 64 {
            if !primes.contains(where: { n % $0 == 0 }) { primes.append(n) }
            n += 1
        }
        return primes.map { fraction(cbrt(Double($0)), $0, cube: true) }
    }()

    private static func fraction(_ guess: Double, _ p: Int, cube: Bool) -> UInt32 {
        // floor(root * 2^32) を整数で確かめて求める。
        var lo = UInt64(guess * 4_294_967_296) - 4096, hi = lo + 8192
        func over(_ x: UInt64) -> Bool {
            // x^3 > p * 2^96 / x^2 > p * 2^64
            let sq = x.multipliedFullWidth(by: x)
            if !cube { return sq.high >= UInt64(p) }
            let (h1, l1) = (sq.high.multipliedFullWidth(by: x), sq.low.multipliedFullWidth(by: x))
            let (mid, carry) = h1.low.addingReportingOverflow(l1.high)
            let top = h1.high + (carry ? 1 : 0)
            _ = l1.low
            return top > UInt64(p) >> 32 || (top == UInt64(p) >> 32 && mid >= UInt64(p) << 32)
        }
        while lo + 1 < hi {
            let m = (lo + hi) / 2
            if over(m) { hi = m } else { lo = m }
        }
        return UInt32(truncatingIfNeeded: lo)
    }

    public static func hash(data: Data) -> [UInt8] {
        var h: [UInt32] = [2, 3, 5, 7, 11, 13, 17, 19].map { fraction(Double($0).squareRoot(), $0, cube: false) }
        for block in paddedBlocks(data) {
            var w = block
            for i in 16..<64 {
                let s0 = rotr(w[i - 15], 7) ^ rotr(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotr(w[i - 2], 17) ^ rotr(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w.append(w[i - 16] &+ s0 &+ w[i - 7] &+ s1)
            }
            var v = h
            for i in 0..<64 {
                let s1 = rotr(v[4], 6) ^ rotr(v[4], 11) ^ rotr(v[4], 25)
                let t1 = v[7] &+ s1 &+ ((v[4] & v[5]) ^ (~v[4] & v[6])) &+ k[i] &+ w[i]
                let s0 = rotr(v[0], 2) ^ rotr(v[0], 13) ^ rotr(v[0], 22)
                let t2 = s0 &+ ((v[0] & v[1]) ^ (v[0] & v[2]) ^ (v[1] & v[2]))
                v = [t1 &+ t2, v[0], v[1], v[2], v[3] &+ t1, v[4], v[5], v[6]]
            }
            for i in 0..<8 { h[i] &+= v[i] }
        }
        return bytes(h)
    }
}

private func rotl(_ x: UInt32, _ n: UInt32) -> UInt32 { (x << n) | (x >> (32 - n)) }
private func rotr(_ x: UInt32, _ n: UInt32) -> UInt32 { (x >> n) | (x << (32 - n)) }
private func bytes(_ words: [UInt32]) -> [UInt8] {
    words.flatMap { w in [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: w >> UInt32($0)) } }
}

private func paddedBlocks(_ data: Data) -> [[UInt32]] {
    var m = [UInt8](data)
    let bits = UInt64(m.count) * 8
    m.append(0x80)
    while m.count % 64 != 56 { m.append(0) }
    for s in stride(from: 56, through: 0, by: -8) { m.append(UInt8(truncatingIfNeeded: bits >> UInt64(s))) }
    return stride(from: 0, to: m.count, by: 64).map { at in
        (0..<16).map { i in
            let j = at + i * 4
            return UInt32(m[j]) << 24 | UInt32(m[j + 1]) << 16 | UInt32(m[j + 2]) << 8 | UInt32(m[j + 3])
        }
    }
}

// MARK: UIKit の代わり（SecretaryActionCenter が見る所だけ）

@MainActor
public final class UIDevice {
    public enum Idiom { case pad, phone }
    public static let current = UIDevice()
    public var userInterfaceIdiom: Idiom { .pad }
    public var name: String { "家のサーバー" }
}

@MainActor
public final class UIApplication {
    nonisolated public static let didBecomeActiveNotification = Notification.Name("ServerNeverActive")
    nonisolated public static let didEnterBackgroundNotification = Notification.Name("ServerNeverBackground")
}

// MARK: PDFKit の代わり（PDF を読む命令はサーバーでは受けないので、どれも「開けない」）

public enum PDFDisplayBox { case cropBox, mediaBox }

public final class PDFPage {
    public var string: String? { nil }
    public var rotation: Int { 0 }
    public func bounds(for box: PDFDisplayBox) -> CGRect { .zero }
    public func copy() -> Any { self }
}

public final class PDFDestination {
    public var page: PDFPage? { nil }
}

public final class PDFOutline {
    public var numberOfChildren: Int { 0 }
    public func child(at index: Int) -> PDFOutline? { nil }
    public var label: String? { nil }
    public var destination: PDFDestination? { nil }
}

public final class PDFDocument {
    public init?(data: Data) { nil }
    public init?(url: URL) { nil }
    public var isLocked: Bool { false }
    public var pageCount: Int { 0 }
    public func page(at index: Int) -> PDFPage? { nil }
    public func index(for page: PDFPage) -> Int { 0 }
    public var outlineRoot: PDFOutline? { nil }
    public func insert(_ page: PDFPage, at index: Int) {}
    public func write(to url: URL) -> Bool { false }
}
