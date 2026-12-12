import Foundation

/// ページの操作を元に戻す・やり直す時に、ノートの `extra` のうち「その操作が変えたキー」だけを戻すための差分。
///
/// 前は `extra` を丸ごと覚えて戻していたので、ページの操作の後にほかの所で書いた項目
/// （AI との会話・しおり・目次・単語帳・お気に入りなど）まで、元に戻すで一緒に消えていた。
/// ここでは、操作の前後で増えた・消えた・変わったキーだけを覚え、元に戻す時は今の `extra` にそれだけを重ねる。
/// ほかのキーは今のまま残る。
///
/// 差分はいちばん上のキーごとに取る（中までは見ない）。ノートの `extra` の値は、それぞれが一つのまとまり
/// （`outline`・`toc` と `tocMeta`・`chat` など）で、中を半分だけ戻すと、目次と目次の記録の食い違いのように
/// 中身の合わない形になりうるため。ページごとの中身（テキスト・付箋・背景）は `pages` の側にあり、別に戻す。
struct ExtraUndoPatch: Equatable, Sendable {
    /// キー → 戻した後の値。nil は「このキーを消す」。
    let changes: [String: FlutterJSON?]

    init(changes: [String: FlutterJSON?]) {
        self.changes = changes
    }

    /// `from` を `to` にするのに要るキーだけを集める（増えた・消えた・変わったキー）。
    init(from: [String: FlutterJSON], to: [String: FlutterJSON]) {
        var changes: [String: FlutterJSON?] = [:]
        for (key, value) in to where from[key] != value {
            changes.updateValue(value, forKey: key)
        }
        for key in from.keys where to[key] == nil {
            changes.updateValue(nil, forKey: key)
        }
        self.changes = changes
    }

    var isEmpty: Bool { changes.isEmpty }

    /// 今の `extra` に、この差分のキーだけを重ねる。ほかのキーは今のまま。
    func applied(to current: [String: FlutterJSON]) -> [String: FlutterJSON] {
        var result = current
        for (key, value) in changes {
            if let value {
                result[key] = value
            } else {
                result.removeValue(forKey: key)
            }
        }
        return result
    }
}
