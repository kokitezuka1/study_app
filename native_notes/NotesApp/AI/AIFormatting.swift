import Foundation
import UIKit

// AI の答えの見せ方（Markdown を UIKit の文字にする）と、書き換えの前後の差分。

/// AI の答えの Markdown を、見せる文字にする（見出し・箇条書き・太字・斜体・コード）。
enum AIMarkdown {
    nonisolated static func attributed(_ text: String, textStyle: UIFont.TextStyle = .body, color: UIColor = .label) -> NSAttributedString {
        let base = UIFont.preferredFont(forTextStyle: textStyle)
        let out = NSMutableAttributedString()
        let lines = text.components(separatedBy: "\n")
        for (index, raw) in lines.enumerated() {
            var line = raw
            var font = base
            var level = 0
            while line.hasPrefix("#") {
                line.removeFirst()
                level += 1
            }
            if level > 0 {
                line = line.trimmingCharacters(in: .whitespaces)
                let style: UIFont.TextStyle = level <= 1 ? .title3 : (level == 2 ? .headline : .subheadline)
                let heading = UIFont.preferredFont(forTextStyle: style)
                font = heading.fontDescriptor.withSymbolicTraits(.traitBold).map { UIFont(descriptor: $0, size: 0) } ?? heading
            } else {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                    let indent = line.prefix { $0 == " " }
                    line = String(indent) + "• " + String(trimmed.dropFirst(2))
                }
            }
            out.append(inline(line, font: font, color: color))
            if index < lines.count - 1 {
                out.append(NSAttributedString(string: "\n", attributes: [.font: base, .foregroundColor: color]))
            }
        }
        return out
    }

    /// 1行の中の太字・斜体・コード。
    nonisolated static func inline(_ line: String, font: UIFont, color: UIColor) -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        guard let parsed = try? AttributedString(markdown: line, options: options) else {
            return NSAttributedString(string: line, attributes: [.font: font, .foregroundColor: color])
        }
        let out = NSMutableAttributedString()
        for run in parsed.runs {
            let piece = String(parsed[run.range].characters)
            var runFont = font
            if let intent = run.inlinePresentationIntent {
                var traits = font.fontDescriptor.symbolicTraits
                if intent.contains(.stronglyEmphasized) { traits.insert(.traitBold) }
                if intent.contains(.emphasized) { traits.insert(.traitItalic) }
                if let descriptor = font.fontDescriptor.withSymbolicTraits(traits) {
                    runFont = UIFont(descriptor: descriptor, size: 0)
                }
                if intent.contains(.code) {
                    runFont = UIFont.monospacedSystemFont(ofSize: font.pointSize * 0.95, weight: .regular)
                }
            }
            out.append(NSAttributedString(string: piece, attributes: [.font: runFont, .foregroundColor: color]))
        }
        return out
    }
}

/// 書き換えの前後の差分（文字ごと）。下見で、消える所を赤の取り消し線、増える所を緑で見せる。
enum AITextDiff {
    enum Kind: Equatable, Sendable {
        case same
        case removed
        case inserted
    }

    struct Segment: Equatable, Sendable {
        var text: String
        var kind: Kind
    }

    /// 前の文（same と removed）と後の文（same と inserted）の区切り。
    nonisolated static func segments(before: String, after: String) -> (before: [Segment], after: [Segment]) {
        let old = Array(before), new = Array(after)
        let difference = new.difference(from: old)
        var removed = Set<Int>(), inserted = Set<Int>()
        for change in difference {
            switch change {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        return (
            group(old, marked: removed, as: .removed),
            group(new, marked: inserted, as: .inserted)
        )
    }

    private static func group(_ chars: [Character], marked: Set<Int>, as kind: Kind) -> [Segment] {
        var result: [Segment] = []
        for (i, c) in chars.enumerated() {
            let k: Kind = marked.contains(i) ? kind : .same
            if let last = result.last, last.kind == k {
                result[result.count - 1].text.append(c)
            } else {
                result.append(Segment(text: String(c), kind: k))
            }
        }
        return result
    }

    /// 差分を色つきの文字にする。
    nonisolated static func attributed(_ segments: [Segment], font: UIFont) -> NSAttributedString {
        let out = NSMutableAttributedString()
        for segment in segments {
            var attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.label]
            switch segment.kind {
            case .same:
                break
            case .removed:
                attributes[.foregroundColor] = UIColor.systemRed
                attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
                attributes[.backgroundColor] = UIColor.systemRed.withAlphaComponent(0.12)
            case .inserted:
                attributes[.foregroundColor] = UIColor.systemGreen
                attributes[.backgroundColor] = UIColor.systemGreen.withAlphaComponent(0.15)
            }
            out.append(NSAttributedString(string: segment.text, attributes: attributes))
        }
        return out
    }
}
