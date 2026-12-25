// FloatingMemo のテスト（アプリには入りません。bash Tests/run-tests.sh で実行）
// Markdown の変換、編集中の入力補助、プレビューのチェック切り替え、色分けを確かめる。

import AppKit

var passed = 0
var failed = 0

func check(_ condition: Bool, _ name: String, line: Int = #line) {
    if condition {
        passed += 1
    } else {
        failed += 1
        print("✗ \(name)（Tests/main.swift:\(line)）")
    }
}

func checkEqual(_ actual: String?, _ expected: String?, _ name: String, line: Int = #line) {
    if actual == expected {
        passed += 1
    } else {
        failed += 1
        print("✗ \(name)（Tests/main.swift:\(line)）")
        print("    期待: \(String(reflecting: expected))")
        print("    実際: \(String(reflecting: actual))")
    }
}

func contains(_ html: String, _ part: String, _ name: String, line: Int = #line) {
    check(html.contains(part), "\(name): 「\(part)」が含まれる", line: line)
}

// MARK: - Markdown → HTML

func testMarkdownToHTML() {
    contains(Markdown.toHTML("# 見出し"), "<h1>見出し</h1>", "見出し1")
    contains(Markdown.toHTML("### 小見出し"), "<h3>小見出し</h3>", "見出し3")
    contains(Markdown.toHTML("**太字** と *斜体*"), "<strong>太字</strong>", "太字")
    contains(Markdown.toHTML("**太字** と *斜体*"), "<em>斜体</em>", "斜体")
    contains(Markdown.toHTML("~~消す~~"), "<del>消す</del>", "取り消し線")
    contains(Markdown.toHTML("`a*b*c`"), "<code>a*b*c</code>", "インラインコードの中は飾らない")
    contains(Markdown.toHTML("[Google](https://google.com)"), "<a href=\"https://google.com\">Google</a>", "リンク")
    contains(Markdown.toHTML("https://example.com"), "<a href=\"https://example.com\">https://example.com</a>", "そのまま書いたURL")
    check(!Markdown.toHTML("[x](javascript:alert(1))").contains("href=\"javascript"), "javascript: のリンクは作らない")
    contains(Markdown.toHTML("<script>alert(1)</script>"), "&lt;script&gt;", "HTMLはそのまま表示（エスケープ）")
    contains(Markdown.toHTML("1行目\n2行目"), "1行目<br>2行目", "改行はそのまま改行")
    contains(Markdown.toHTML("> 引用"), "<blockquote><p>引用</p>", "引用")
    contains(Markdown.toHTML("---"), "<hr>", "区切り線")

    let code = Markdown.toHTML("```\n**そのまま**\n<b>\n```")
    contains(code, "<pre><code>**そのまま**\n&lt;b&gt;</code></pre>", "コードブロック")

    let table = Markdown.toHTML("| 曜日 | 予定 |\n|---|---|\n| 月 | 過去問 |")
    contains(table, "<th>曜日</th><th>予定</th>", "表の見出し")
    contains(table, "<td>月</td><td>過去問</td>", "表の中身")

    let list = Markdown.toHTML("- a\n    - b\n- c")
    checkEqual(list.trimmingCharacters(in: .whitespacesAndNewlines),
               "<ul><li>a<ul><li>b</li></ul></li><li>c</li></ul>", "入れ子の箇条書き")
    let ordered = Markdown.toHTML("1. 一\n2. 二")
    contains(ordered, "<ol><li>一</li><li>二</li></ol>", "番号付き")
}

// MARK: - プレビューのチェックボックス

func testTaskCheckboxes() {
    let html = Markdown.toHTML("- [ ] 未完了\n- [x] 済み\n- ふつう")
    contains(html, "href=\"memotask:0\"", "1つ目のチェックボックスは0番")
    contains(html, "href=\"memotask:1\"", "2つ目のチェックボックスは1番")
    contains(html, "<li class=\"task done\"><a class=\"box checked\"", "済みの項目は checked")
    contains(html, "<span>済み</span>", "済みの項目の文字は span で囲む（取り消し線用）")
    check(!html.contains("memotask:2"), "ふつうの項目にはチェックボックスを付けない")

    let page = Markdown.page(body: html, fontSize: 15)
    contains(page, "li.done > span", "済みの項目の文字に取り消し線のCSS")
    contains(page, "line-through", "取り消し線")

    checkEqual(Markdown.toggledTask(in: "- [ ] a\n- [x] b", index: 0), "- [x] a\n- [x] b", "0番を済みにする")
    checkEqual(Markdown.toggledTask(in: "- [ ] a\n- [x] b", index: 1), "- [ ] a\n- [ ] b", "1番を未完了に戻す")
    checkEqual(Markdown.toggledTask(in: "- [ ] a", index: 5), nil, "ない番号は何もしない")
    checkEqual(Markdown.toggledTask(in: "  1. [X] 番号", index: 0), "  1. [ ] 番号", "番号付き・字下げ・大文字X")
    checkEqual(Markdown.toggledTask(in: "> - [ ] 引用の中", index: 0), "> - [x] 引用の中", "引用の中のチェック")

    let fenced = "```\n- [ ] コードの中\n```\n- [ ] 外"
    checkEqual(Markdown.toggledTask(in: fenced, index: 0), "```\n- [ ] コードの中\n```\n- [x] 外", "コードブロックの中は数えない")

    // プレビューの番号と、切り替えで数える番号が一致すること
    let mixed = """
    # やること
    - [ ] 一
    - ふつう
        - [x] 二（入れ子）
    > - [ ] 三（引用）
    ```
    - [ ] コード
    ```
    1. [ ] 四
    """
    let rendered = Markdown.toHTML(mixed)
    let linkCount = rendered.components(separatedBy: "href=\"memotask:").count - 1
    checkEqual(String(linkCount), String(Markdown.taskMarkRanges(in: mixed).count), "プレビューと切り替えでチェック項目の数が同じ")
    let toggledFourth = Markdown.toggledTask(in: mixed, index: 3) ?? ""
    check(toggledFourth.contains("1. [x] 四"), "4つ目（四）を切り替える")
}

// MARK: - 編集中の入力補助

@MainActor
func makeTextView(_ text: String, cursorAtEnd: Bool = true) -> NSTextView {
    let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
    textView.isRichText = false
    textView.allowsUndo = true
    textView.string = text
    let length = (text as NSString).length
    textView.setSelectedRange(NSRange(location: cursorAtEnd ? length : 0, length: 0))
    return textView
}

@MainActor
func enter(_ text: String) -> (handled: Bool, result: String) {
    let textView = makeTextView(text)
    let handled = MarkdownEditing.handleNewline(in: textView)
    return (handled, textView.string)
}

@MainActor
func testMarkdownEditing() {
    checkEqual(MarkdownEditing.prefix(of: "- a")?.next, "- ", "箇条書きの次の記号")
    checkEqual(MarkdownEditing.prefix(of: "* a")?.next, "* ", "* の箇条書き")
    checkEqual(MarkdownEditing.prefix(of: "9. a")?.next, "10. ", "番号は1つ増える")
    checkEqual(MarkdownEditing.prefix(of: "1) a")?.next, "2) ", "かっこの番号")
    checkEqual(MarkdownEditing.prefix(of: "- [x] a")?.next, "- [ ] ", "チェックは空で続く")
    checkEqual(MarkdownEditing.prefix(of: "> 引用")?.next, "> ", "引用が続く")
    checkEqual(MarkdownEditing.prefix(of: "    - a")?.next, "    - ", "字下げも続く")
    check(MarkdownEditing.prefix(of: "**太字**") == nil, "太字はリストではない")
    check(MarkdownEditing.prefix(of: "---") == nil, "区切り線はリストではない")
    check(MarkdownEditing.prefix(of: "1.5kg") == nil, "小数はリストではない")

    var r = enter("- りんご")
    check(r.handled, "箇条書きでEnterを処理")
    checkEqual(r.result, "- りんご\n- ", "箇条書きが続く")

    r = enter("1. 一")
    checkEqual(r.result, "1. 一\n2. ", "番号が続く")

    r = enter("- [x] 済み")
    checkEqual(r.result, "- [x] 済み\n- [ ] ", "チェックが空で続く")

    r = enter("> 引用")
    checkEqual(r.result, "> 引用\n> ", "引用が続く")

    r = enter("a\n- ")
    checkEqual(r.result, "a\n", "空の項目でEnterすると記号が消える")

    r = enter("    - ")
    checkEqual(r.result, "- ", "入れ子の空の項目でEnterすると1段戻る")

    r = enter("ふつうの文")
    check(!r.handled, "ふつうの文ではEnterを処理しない")

    // 記号より前にカーソルがあるときは、ふつうの改行
    let before = makeTextView("- a", cursorAtEnd: false)
    check(!MarkdownEditing.handleNewline(in: before), "記号より前ではふつうの改行")

    // Tab / Shift+Tab
    let tab = makeTextView("- a")
    check(MarkdownEditing.shiftLines(in: tab, outdent: false), "Tabを処理")
    checkEqual(tab.string, "    - a", "Tabで字下げ")
    check(MarkdownEditing.shiftLines(in: tab, outdent: true), "Shift+Tabを処理")
    checkEqual(tab.string, "- a", "Shift+Tabで字下げを戻す")

    let plain = makeTextView("ふつう")
    check(!MarkdownEditing.shiftLines(in: plain, outdent: false), "ふつうの行ではTabを処理しない")

    let multi = makeTextView("- a\n- b\nc")
    multi.setSelectedRange(NSRange(location: 0, length: (multi.string as NSString).length))
    _ = MarkdownEditing.shiftLines(in: multi, outdent: false)
    checkEqual(multi.string, "    - a\n    - b\nc", "複数行をまとめて字下げ（リストの行だけ）")
}

// MARK: - 色分け

@MainActor
func color(_ textView: NSTextView, at index: Int) -> NSColor? {
    textView.layoutManager?.temporaryAttribute(.foregroundColor, atCharacterIndex: index, effectiveRange: nil) as? NSColor
}

@MainActor
func testHighlighter() {
    let text = "# 見出し\n**太字** `code` [リンク](https://a.com)\n- [x] 済み\n```\n**not**\n```"
    let textView = makeTextView(text)
    MarkdownHighlighter.apply(to: textView)
    let ns = text as NSString

    check(color(textView, at: 0) == MarkdownHighlighter.headingColor, "見出しは水色")
    check(color(textView, at: ns.range(of: "太字").location) == MarkdownHighlighter.emphasisColor, "太字は青")
    check(color(textView, at: ns.range(of: "code").location) == MarkdownHighlighter.codeColor, "インラインコードはワインレッド")
    check(color(textView, at: ns.range(of: "リンク").location) == MarkdownHighlighter.linkColor, "リンクはオレンジ")
    check(color(textView, at: ns.range(of: "-").location) == NSColor.systemPurple, "リストの記号は紫")
    check(color(textView, at: ns.range(of: "not").location) == MarkdownHighlighter.codeColor, "コードブロックの中はコードの色だけ")

    MarkdownHighlighter.clear(textView)
    check(color(textView, at: 0) == nil, "色分けを消せる")
}

// MARK: - 実行

_ = NSApplication.shared
testMarkdownToHTML()
testTaskCheckboxes()
testMarkdownEditing()
testHighlighter()

print("")
print("通過: \(passed)  失敗: \(failed)")
exit(failed == 0 ? 0 : 1)
