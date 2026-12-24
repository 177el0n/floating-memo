// 編集画面の Markdown 色分け
// 文字そのものには手を加えず、表示だけに色を付ける（NSLayoutManager の一時的な属性）。
// そのため、取り消し（⌘Z）や保存される中身、日本語入力の変換中の表示には影響しない。
// 色は Mac のシステムカラーなので、ライト / ダークに合わせて自動で変わる。

import AppKit

enum MarkdownHighlighter {
    struct Rule {
        let regex: NSRegularExpression
        let group: Int
        let attributes: [NSAttributedString.Key: Any]
    }

    static func re(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [.anchorsMatchLines])
    }

    /// ライト / ダークで色を変える
    static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
    }

    static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
        NSColor(srgbRed: r / 255, green: g / 255, blue: b / 255, alpha: 1)
    }

    // 色（ライトでもダークでも読みやすい濃さにしている。VS Code の既定テーマの色味を参考）
    static let headingColor = dynamic(light: rgb(0, 140, 190), dark: rgb(79, 193, 255))    // 水色
    static let emphasisColor = NSColor.systemBlue                                          // 青
    static let codeColor = dynamic(light: rgb(128, 0, 32), dark: rgb(230, 110, 140))      // ワインレッド
    static let linkColor = NSColor.systemOrange                                            // オレンジ

    /// 長すぎるメモは色分けしない（重くならないように）
    static let maxLength = 300_000

    static let codeAttributes: [NSAttributedString.Key: Any] = [
        .foregroundColor: codeColor,
        .backgroundColor: NSColor.quaternaryLabelColor,
    ]

    /// 上から順に色を付ける（あとのものが上書きする）
    static let rules: [Rule] = [
        // 見出し  # 見出し
        Rule(regex: re("^#{1,6}(?:[ \\t].*)?$"), group: 0,
             attributes: [.foregroundColor: headingColor]),
        // 引用  > 文
        Rule(regex: re("^[ \\t]*>.*$"), group: 0,
             attributes: [.foregroundColor: NSColor.systemGreen]),
        // 区切り線  ---
        Rule(regex: re("^[ \\t]*([-*_])(?:[ \\t]*\\1){2,}[ \\t]*$"), group: 0,
             attributes: [.foregroundColor: NSColor.tertiaryLabelColor]),
        // 表の区切り行  |---|---|
        Rule(regex: re("^[ \\t]*\\|?[ \\t]*:?-{3,}:?[ \\t]*(?:\\|[ \\t]*:?-{3,}:?[ \\t]*)*\\|?[ \\t]*$"), group: 0,
             attributes: [.foregroundColor: NSColor.tertiaryLabelColor]),
        // 済みのチェック項目の本文  - [x] 本文
        Rule(regex: re("^[ \\t]*(?:[-*+]|\\d+[.)])[ \\t]+\\[[xX]\\][ \\t]+(.*)$"), group: 1,
             attributes: [.foregroundColor: NSColor.secondaryLabelColor,
                          .strikethroughStyle: NSUnderlineStyle.single.rawValue]),
        // リストの記号  -  *  +  1.
        Rule(regex: re("^[ \\t]*([-*+]|\\d+[.)])(?=[ \\t])"), group: 1,
             attributes: [.foregroundColor: NSColor.systemPurple]),
        // チェックボックス  [ ]  [x]
        Rule(regex: re("^[ \\t]*(?:[-*+]|\\d+[.)])[ \\t]+(\\[[ xX]\\])"), group: 1,
             attributes: [.foregroundColor: NSColor.systemPurple]),
        // 表の縦線  |
        Rule(regex: re("^[ \\t]*\\|.*\\|[ \\t]*$"), group: 0,
             attributes: [:]),
        // 太字  **太字**  __太字__
        Rule(regex: re("\\*\\*[^*\\n]+?\\*\\*|__[^_\\n]+?__"), group: 0,
             attributes: [.foregroundColor: emphasisColor]),
        // 斜体  *斜体*
        Rule(regex: re("(?<![*\\w])\\*(?![\\s*])[^*\\n]+?(?<![\\s*])\\*(?![*\\w])"), group: 0,
             attributes: [.foregroundColor: emphasisColor]),
        // 取り消し線  ~~線~~
        Rule(regex: re("~~[^~\\n]+?~~"), group: 0,
             attributes: [.foregroundColor: NSColor.secondaryLabelColor,
                          .strikethroughStyle: NSUnderlineStyle.single.rawValue]),
        // リンク  [文字](URL)
        Rule(regex: re("\\[[^\\]\\n]+\\]\\([^)\\s]+\\)"), group: 0,
             attributes: [.foregroundColor: linkColor]),
        // そのまま書いた URL
        Rule(regex: re("https?://[^\\s<>()]+"), group: 0,
             attributes: [.foregroundColor: linkColor,
                          .underlineStyle: NSUnderlineStyle.single.rawValue]),
        // インラインコード  `コード`
        Rule(regex: re("`[^`\\n]+`"), group: 0,
             attributes: codeAttributes),
    ]

    /// 表の行の「|」だけを薄くする
    static let pipeRegex = try! NSRegularExpression(pattern: "\\|")

    /// コードブロック  ``` 〜 ```（閉じていなければ最後まで）
    static let fenceRegex = re("^[ \\t]*```[^\\n]*$[\\s\\S]*?(?:^[ \\t]*```[^\\n]*$|\\z)")

    static let keys: [NSAttributedString.Key] = [.foregroundColor, .backgroundColor, .strikethroughStyle, .underlineStyle]

    /// 色分けを消す
    static func clear(_ textView: NSTextView) {
        guard let layoutManager = textView.layoutManager else { return }
        let full = NSRange(location: 0, length: (textView.string as NSString).length)
        for key in keys {
            layoutManager.removeTemporaryAttribute(key, forCharacterRange: full)
        }
    }

    /// メモ全体に色を付け直す
    static func apply(to textView: NSTextView) {
        guard let layoutManager = textView.layoutManager else { return }
        clear(textView)
        let text = textView.string
        let length = (text as NSString).length
        guard length > 0, length <= maxLength else { return }
        let full = NSRange(location: 0, length: length)

        let fences = fenceRegex.matches(in: text, range: full).map { $0.range }
        func insideFence(_ range: NSRange) -> Bool {
            fences.contains { NSIntersectionRange($0, range).length > 0 }
        }

        for rule in rules {
            for match in rule.regex.matches(in: text, range: full) {
                let range = match.range(at: rule.group)
                guard range.location != NSNotFound, range.length > 0, !insideFence(range) else { continue }
                if rule.attributes.isEmpty {
                    // 表の行: 縦線だけ薄く
                    for pipe in pipeRegex.matches(in: text, range: range) {
                        layoutManager.addTemporaryAttributes([.foregroundColor: NSColor.tertiaryLabelColor],
                                                             forCharacterRange: pipe.range)
                    }
                } else {
                    layoutManager.addTemporaryAttributes(rule.attributes, forCharacterRange: range)
                }
            }
        }

        for range in fences {
            layoutManager.addTemporaryAttributes(codeAttributes, forCharacterRange: range)
        }
    }
}
