// Markdown をプレビュー用の HTML に変換する（外部ライブラリなし）
// 対応: 見出し / 箇条書き・番号付き（入れ子）/ チェックボックス（押せる）/ 引用 / コードブロック /
//       表 / 区切り線 / 太字・斜体・取り消し線 / インラインコード / リンク

import Foundation

enum Markdown {

    /// チェックボックスを押したときのリンク（memotask:番号）。番号は上から何番目のチェック項目か
    static let taskScheme = "memotask"
    static let taskMarker = "\u{2}TASK\u{2}"

    /// メモ全体を HTML の本文に変換する
    static func toHTML(_ source: String) -> String {
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.components(separatedBy: "\n")
        let html = renderBlocks(lines)
        // チェックボックスに上から順に番号を振る
        let parts = html.components(separatedBy: taskMarker)
        var numbered = parts[0]
        for (index, part) in parts.dropFirst().enumerated() {
            numbered += String(index) + part
        }
        return numbered
    }

    // MARK: - ブロック（行単位）

    static func renderBlocks(_ lines: [String]) -> String {
        var html = ""
        var i = 0
        var paragraph: [String] = []

        func flushParagraph() {
            if !paragraph.isEmpty {
                html += "<p>" + paragraph.map { inline($0) }.joined(separator: "<br>") + "</p>\n"
                paragraph.removeAll()
            }
        }

        while i < lines.count {
            let line = lines[i]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // 空行
            if trimmed.isEmpty {
                flushParagraph()
                i += 1
                continue
            }

            // コードブロック ```
            if trimmed.hasPrefix("```") {
                flushParagraph()
                var code: [String] = []
                i += 1
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(lines[i])
                    i += 1
                }
                i += 1 // 閉じの ``` を飛ばす
                html += "<pre><code>" + escape(code.joined(separator: "\n")) + "</code></pre>\n"
                continue
            }

            // 見出し #
            if let h = heading(trimmed) {
                flushParagraph()
                html += "<h\(h.level)>" + inline(h.text) + "</h\(h.level)>\n"
                i += 1
                continue
            }

            // 区切り線
            if isRule(trimmed) {
                flushParagraph()
                html += "<hr>\n"
                i += 1
                continue
            }

            // 引用 >
            if trimmed.hasPrefix(">") {
                flushParagraph()
                var inner: [String] = []
                while i < lines.count {
                    let t = lines[i].trimmingCharacters(in: .whitespaces)
                    guard t.hasPrefix(">") else { break }
                    var rest = String(t.dropFirst())
                    if rest.hasPrefix(" ") { rest = String(rest.dropFirst()) }
                    inner.append(rest)
                    i += 1
                }
                html += "<blockquote>" + renderBlocks(inner) + "</blockquote>\n"
                continue
            }

            // 表 | a | b |
            if line.contains("|"), i + 1 < lines.count, isTableSeparator(lines[i + 1]) {
                flushParagraph()
                var table = "<table><thead><tr>"
                for cell in tableCells(line) { table += "<th>" + inline(cell) + "</th>" }
                table += "</tr></thead><tbody>"
                i += 2
                while i < lines.count, lines[i].contains("|"),
                      !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    table += "<tr>"
                    for cell in tableCells(lines[i]) { table += "<td>" + inline(cell) + "</td>" }
                    table += "</tr>"
                    i += 1
                }
                html += table + "</tbody></table>\n"
                continue
            }

            // 箇条書き・番号付き
            if listItem(line) != nil {
                flushParagraph()
                var block: [String] = []
                while i < lines.count, listItem(lines[i]) != nil {
                    block.append(lines[i])
                    i += 1
                }
                html += renderList(block)
                continue
            }

            // ふつうの文（改行はそのまま改行として表示）
            paragraph.append(line)
            i += 1
        }
        flushParagraph()
        return html
    }

    static func heading(_ t: String) -> (level: Int, text: String)? {
        var level = 0
        for ch in t {
            if ch == "#" { level += 1 } else { break }
        }
        guard level >= 1, level <= 6 else { return nil }
        let rest = t.dropFirst(level)
        guard rest.isEmpty || rest.hasPrefix(" ") else { return nil }
        return (level, rest.trimmingCharacters(in: .whitespaces))
    }

    static func isRule(_ t: String) -> Bool {
        let compact = t.replacingOccurrences(of: " ", with: "")
        guard compact.count >= 3, let first = compact.first, "-*_".contains(first) else { return false }
        return compact.allSatisfy { $0 == first }
    }

    // MARK: - リスト

    struct ListLine {
        let indent: Int
        let ordered: Bool
        let text: String
    }

    static let listRegex = try! NSRegularExpression(pattern: "^(\\s*)([-*+]|\\d+[.)])\\s+(.*)$")

    static func listItem(_ line: String) -> ListLine? {
        let range = NSRange(line.startIndex..., in: line)
        guard let m = listRegex.firstMatch(in: line, range: range),
              let r1 = Range(m.range(at: 1), in: line),
              let r2 = Range(m.range(at: 2), in: line),
              let r3 = Range(m.range(at: 3), in: line) else { return nil }
        let indent = line[r1].replacingOccurrences(of: "\t", with: "    ").count
        let marker = String(line[r2])
        let ordered = marker.first?.isNumber ?? false
        return ListLine(indent: indent, ordered: ordered, text: String(line[r3]))
    }

    static func renderList(_ block: [String]) -> String {
        var html = ""
        var stack: [(indent: Int, tag: String)] = []

        for raw in block {
            guard let item = listItem(raw) else { continue }
            let tag = item.ordered ? "ol" : "ul"

            while let last = stack.last, item.indent < last.indent {
                html += "</li></\(last.tag)>"
                stack.removeLast()
            }

            if let last = stack.last, item.indent == last.indent {
                html += "</li>"
                if last.tag != tag {
                    html += "</\(last.tag)><\(tag)>"
                    stack[stack.count - 1] = (item.indent, tag)
                }
            } else {
                html += "<\(tag)>"
                stack.append((item.indent, tag))
            }

            html += listItemHTML(item.text)
        }

        while let last = stack.popLast() {
            html += "</li></\(last.tag)>"
        }
        return html + "\n"
    }

    static func listItemHTML(_ text: String) -> String {
        let lower = text.lowercased()
        if lower.hasPrefix("[ ] ") || lower == "[ ]" {
            return "<li class=\"task\"><a class=\"box\" href=\"\(taskScheme):\(taskMarker)\" title=\"押すと済みにします\"></a> "
                + "<span>" + inline(String(text.dropFirst(3)).trimmingCharacters(in: .whitespaces)) + "</span>"
        }
        if lower.hasPrefix("[x] ") || lower == "[x]" {
            return "<li class=\"task done\"><a class=\"box checked\" href=\"\(taskScheme):\(taskMarker)\" title=\"押すと未完了に戻します\"></a> "
                + "<span>" + inline(String(text.dropFirst(3)).trimmingCharacters(in: .whitespaces)) + "</span>"
        }
        return "<li>" + inline(text)
    }

    // MARK: - チェック項目の切り替え（プレビューのチェックボックス用）

    /// チェック項目の行（引用の中も含む）。かっこの中の 1 文字を取り出す
    static let taskLineRegex = try! NSRegularExpression(
        pattern: "^(?:[ \\t]*>[ \\t]?)*[ \\t]*(?:[-*+]|\\d+[.)])[ \\t]+\\[([ xX])\\](?:[ \\t]|$)")

    /// チェック項目のかっこの中の位置を、上から順に返す（コードブロックの中は除く）
    static func taskMarkRanges(in text: String) -> [NSRange] {
        let ns = text as NSString
        var ranges: [NSRange] = []
        var position = 0
        var inFence = false
        while position < ns.length {
            let lineRange = ns.lineRange(for: NSRange(location: position, length: 0))
            position = NSMaxRange(lineRange)
            let line = ns.substring(with: lineRange)
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                inFence.toggle()
                continue
            }
            if inFence { continue }
            let lineNS = line as NSString
            guard let match = taskLineRegex.firstMatch(
                in: line, range: NSRange(location: 0, length: lineNS.length)) else { continue }
            let mark = match.range(at: 1)
            ranges.append(NSRange(location: lineRange.location + mark.location, length: 1))
        }
        return ranges
    }

    /// 上から index 番目のチェック項目について、書き換える位置と新しい文字（" " ⇄ "x"）を返す
    static func taskToggle(in text: String, index: Int) -> (range: NSRange, replacement: String)? {
        let ranges = taskMarkRanges(in: text)
        guard index >= 0, index < ranges.count else { return nil }
        let range = ranges[index]
        let current = (text as NSString).substring(with: range)
        return (range, current == " " ? "x" : " ")
    }

    /// 文字列だけで切り替えた結果（テスト用）
    static func toggledTask(in text: String, index: Int) -> String? {
        guard let change = taskToggle(in: text, index: index) else { return nil }
        return (text as NSString).replacingCharacters(in: change.range, with: change.replacement)
    }

    // MARK: - 表

    static let separatorRegex = try! NSRegularExpression(
        pattern: "^\\s*\\|?\\s*:?-{3,}:?\\s*(\\|\\s*:?-{3,}:?\\s*)*\\|?\\s*$")

    static func isTableSeparator(_ line: String) -> Bool {
        let range = NSRange(line.startIndex..., in: line)
        return separatorRegex.firstMatch(in: line, range: range) != nil
    }

    static func tableCells(_ line: String) -> [String] {
        var t = line.trimmingCharacters(in: .whitespaces)
        if t.hasPrefix("|") { t.removeFirst() }
        if t.hasSuffix("|") { t.removeLast() }
        return t.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespaces) }
    }

    // MARK: - 行の中の飾り

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    static func replace(_ s: String, _ pattern: String, _ template: String) -> String {
        guard let re = try? NSRegularExpression(pattern: pattern) else { return s }
        return re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: template)
    }

    static let codeSpanRegex = try! NSRegularExpression(pattern: "`([^`]+)`")

    static func inline(_ text: String) -> String {
        var s = escape(text)

        // `コード` は中身を飾らないように一時的に退避する
        var codes: [String] = []
        let range = NSRange(s.startIndex..., in: s)
        for m in codeSpanRegex.matches(in: s, range: range).reversed() {
            guard let whole = Range(m.range, in: s), let inner = Range(m.range(at: 1), in: s) else { continue }
            codes.append("<code>" + String(s[inner]) + "</code>")
            s.replaceSubrange(whole, with: "\u{1}\(codes.count - 1)\u{1}")
        }

        // リンク（http / https / mailto だけ）
        s = replace(s, "\\[([^\\]]+)\\]\\(((?:https?|mailto):[^\\s)]+)\\)", "<a href=\"$2\">$1</a>")
        // そのまま書いた URL
        s = replace(s, "(?<![\"'>=])(https?://[^\\s<]+)", "<a href=\"$1\">$1</a>")
        // 太字・取り消し線・斜体
        s = replace(s, "\\*\\*(.+?)\\*\\*", "<strong>$1</strong>")
        s = replace(s, "__(.+?)__", "<strong>$1</strong>")
        s = replace(s, "~~(.+?)~~", "<del>$1</del>")
        s = replace(s, "(?<![\\*\\w])\\*(?!\\s)(.+?)(?<!\\s)\\*(?![\\*\\w])", "<em>$1</em>")

        // 退避したコードを戻す
        for (index, code) in codes.enumerated() {
            s = s.replacingOccurrences(of: "\u{1}\(index)\u{1}", with: code)
        }
        return s
    }

    // MARK: - ページ全体

    static func page(body: String, fontSize: CGFloat) -> String {
        """
        <!DOCTYPE html>
        <html><head><meta charset="utf-8">
        <style>
        :root { color-scheme: light dark; }
        body { font-family: -apple-system, "Hiragino Sans", sans-serif; font-size: \(Int(fontSize))px;
               line-height: 1.6; margin: 10px 14px; word-wrap: break-word; }
        h1, h2, h3, h4, h5, h6 { line-height: 1.3; margin: 0.8em 0 0.4em; }
        h1 { font-size: 1.6em; border-bottom: 1px solid rgba(127,127,127,.3); padding-bottom: .2em; }
        h2 { font-size: 1.35em; border-bottom: 1px solid rgba(127,127,127,.2); padding-bottom: .15em; }
        h3 { font-size: 1.15em; }
        h1:first-child, h2:first-child, h3:first-child, p:first-child { margin-top: 0; }
        p { margin: 0 0 .7em; }
        ul, ol { margin: 0 0 .7em; padding-left: 1.5em; }
        li.task { list-style: none; margin-left: -1.3em; }
        li.done > span { color: gray; text-decoration: line-through; }
        a.box { display: inline-block; width: .9em; height: .9em; margin-right: .3em; vertical-align: -0.1em;
                border: 1.5px solid #9aa2ad; border-radius: 3px; text-decoration: none; position: relative;
                cursor: pointer; box-sizing: border-box; }
        a.box:hover { border-color: #2f7cf6; }
        a.box.checked { background: #2f7cf6; border-color: #2f7cf6; }
        a.box.checked::after { content: ""; position: absolute; left: .25em; top: .06em; width: .22em; height: .45em;
                border: solid #fff; border-width: 0 .12em .12em 0; transform: rotate(45deg); }
        code { font-family: ui-monospace, Menlo, monospace; font-size: .9em;
               background: rgba(127,127,127,.15); padding: .1em .3em; border-radius: 4px; }
        pre { background: rgba(127,127,127,.12); padding: .7em; border-radius: 6px; overflow-x: auto; }
        pre code { background: none; padding: 0; }
        blockquote { margin: 0 0 .7em; padding: 0 .8em; border-left: 3px solid rgba(127,127,127,.4); color: gray; }
        table { border-collapse: collapse; margin: 0 0 .7em; }
        th, td { border: 1px solid rgba(127,127,127,.35); padding: .25em .6em; }
        th { background: rgba(127,127,127,.12); }
        hr { border: none; border-top: 1px solid rgba(127,127,127,.35); margin: 1em 0; }
        a { color: #2f7cf6; }
        .empty { color: gray; }
        </style></head>
        <body>\(body.isEmpty ? "<p class=\"empty\">（まだ何も書かれていません）</p>" : body)</body></html>
        """
    }
}
