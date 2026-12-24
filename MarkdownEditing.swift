// 編集画面での Markdown 入力補助
// - 箇条書き・番号付き・チェックボックス・引用の行で Enter → 次の行にも同じ記号を付ける（番号は +1）
// - 中身が空の項目で Enter → 字下げがあれば1段戻す、なければ記号を消してリストを終える
// - Tab / Shift+Tab → リストや引用の行を字下げ / 字下げ解除
// - 日本語入力の変換中（確定前）の Enter には反応しない
// - Option+Enter はふつうの改行（記号を付けない）

import AppKit

enum MarkdownEditing {
    /// 1段の字下げ（スペース4つ）
    static let indentUnit = "    "

    struct Prefix {
        let indent: String  // 行頭の字下げ
        let full: String    // 行頭の記号部分すべて（字下げ含む）
        let next: String    // 次の行に付ける記号（字下げ含む）
    }

    static let prefixRegex = try! NSRegularExpression(pattern:
        "^([ \\t]*)(?:([-*+])([ \\t]+)(\\[[ xX]\\][ \\t]+)?|(\\d{1,9})([.)])([ \\t]+)(\\[[ xX]\\][ \\t]+)?|(>[ \\t]?))")

    /// 行がリスト・引用で始まっていれば、その記号を返す
    static func prefix(of line: String) -> Prefix? {
        let ns = line as NSString
        guard let m = prefixRegex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else {
            return nil
        }
        func group(_ index: Int) -> String? {
            let r = m.range(at: index)
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
        let indent = group(1) ?? ""
        let full = ns.substring(with: m.range)

        if let bullet = group(2) {
            let space = group(3) ?? " "
            let check = group(4) != nil ? "[ ] " : ""
            return Prefix(indent: indent, full: full, next: indent + bullet + space + check)
        }
        if let numberText = group(5), let number = Int(numberText) {
            let delimiter = group(6) ?? "."
            let space = group(7) ?? " "
            let check = group(8) != nil ? "[ ] " : ""
            return Prefix(indent: indent, full: full, next: indent + String(number + 1) + delimiter + space + check)
        }
        if group(9) != nil {
            return Prefix(indent: indent, full: full, next: indent + "> ")
        }
        return nil
    }

    /// カーソルのある行（改行文字を除く）の範囲
    static func currentLineRange(_ ns: NSString, at location: Int) -> NSRange {
        let lineRange = ns.lineRange(for: NSRange(location: location, length: 0))
        var end = NSMaxRange(lineRange)
        while end > lineRange.location {
            let ch = ns.character(at: end - 1)
            if ch == 10 || ch == 13 { end -= 1 } else { break }
        }
        return NSRange(location: lineRange.location, length: end - lineRange.location)
    }

    /// 取り消し（⌘Z）できる形で書き換える
    static func replace(_ textView: NSTextView, _ range: NSRange, with text: String, select: NSRange? = nil) {
        guard textView.shouldChangeText(in: range, replacementString: text) else { return }
        textView.replaceCharacters(in: range, with: text)
        textView.didChangeText()
        let selection = select ?? NSRange(location: range.location + (text as NSString).length, length: 0)
        textView.setSelectedRange(selection)
        textView.scrollRangeToVisible(selection)
    }

    // MARK: Enter

    /// Enter を処理したら true（false ならふつうの改行）
    static func handleNewline(in textView: NSTextView) -> Bool {
        if textView.hasMarkedText() { return false }   // 変換中は何もしない
        let selection = textView.selectedRange()
        guard selection.length == 0 else { return false }

        let ns = textView.string as NSString
        let lineRange = currentLineRange(ns, at: selection.location)
        let line = ns.substring(with: lineRange)
        guard let p = prefix(of: line) else { return false }

        let prefixLength = (p.full as NSString).length
        let cursorInLine = selection.location - lineRange.location
        guard cursorInLine >= prefixLength else { return false }   // 記号より前なら、ふつうの改行

        let rest = (line as NSString).substring(from: prefixLength).trimmingCharacters(in: .whitespaces)
        if rest.isEmpty {
            if !p.indent.isEmpty {
                // 入れ子の空の項目 → 1段戻す
                let removeCount = removableIndent(line)
                replace(textView, NSRange(location: lineRange.location, length: removeCount), with: "",
                        select: NSRange(location: selection.location - removeCount, length: 0))
            } else {
                // 空の項目 → 記号を消してリストを終える
                replace(textView, lineRange, with: "")
            }
            return true
        }

        replace(textView, selection, with: "\n" + p.next)
        return true
    }

    // MARK: Tab / Shift+Tab

    /// 行頭から外せる字下げの文字数（スペース最大4つ、またはタブ1つ）
    static func removableIndent(_ line: String) -> Int {
        if line.hasPrefix("\t") { return 1 }
        var count = 0
        for ch in line {
            if ch == " " && count < indentUnit.count { count += 1 } else { break }
        }
        return count
    }

    /// Tab / Shift+Tab を処理したら true（リストでも引用でもない行なら false）
    static func shiftLines(in textView: NSTextView, outdent: Bool) -> Bool {
        if textView.hasMarkedText() { return false }
        let selection = textView.selectedRange()
        let ns = textView.string as NSString
        let block = ns.lineRange(for: selection)
        let original = ns.substring(with: block)

        var lines = original.components(separatedBy: "\n")
        var touched = false
        var firstDelta = 0
        for index in lines.indices {
            let line = lines[index]
            guard !line.isEmpty, prefix(of: line) != nil else { continue }
            var delta = 0
            if outdent {
                let count = removableIndent(line)
                if count > 0 {
                    lines[index] = String(line.dropFirst(count))
                    delta = -count
                }
            } else {
                lines[index] = indentUnit + line
                delta = indentUnit.count
            }
            if !touched { firstDelta = delta }
            touched = true
        }
        guard touched else { return false }

        let updated = lines.joined(separator: "\n")
        if updated == original { return true }

        let newSelection: NSRange
        if selection.length == 0 {
            // カーソルは同じ文字の位置に残す
            let location = max(block.location, selection.location + firstDelta)
            newSelection = NSRange(location: location, length: 0)
        } else {
            newSelection = NSRange(location: block.location, length: (updated as NSString).length)
        }
        replace(textView, block, with: updated, select: newSelection)
        return true
    }
}
