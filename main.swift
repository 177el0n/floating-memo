// FloatingMemo — どのデスクトップ・フルスクリーンにもついてくる、前面固定できるメモ
// メモは何枚でも開けます。Markdown で書いて、プレビューで見られます。
// Markdown の変換は Markdown.swift、編集中の入力補助は MarkdownEditing.swift、
// 編集画面の色分けは MarkdownHighlighter.swift。
// ビルド方法は README.md / build.sh を見てください。

import AppKit
import WebKit

// MARK: - 設定の名前

enum Keys {
    static let follow = "followAllSpaces"         // 常についてくる（全デスクトップ・フルスクリーン）
    static let onTop = "alwaysOnTop"              // 常に前面
    static let followScreen = "followMouseScreen" // マウスのある画面（ディスプレイ）へ移動
    static let fontSize = "fontSize"
    static let markdownAssist = "markdownAssist"  // 編集中の Markdown 入力補助
    static let syntaxColors = "syntaxColors"      // 編集画面の色分け
    static let memos = "memos"                    // メモの一覧（id・表示中か・プレビューか・位置の保存名）
    static let previewMode = "previewMode"        // 前のバージョンの設定（1枚目のメモに引き継ぐ）
}

let defaultFontSize: CGFloat = 15

func clamp01(_ v: CGFloat) -> CGFloat { min(max(v, 0), 1) }

// MARK: - メモのウィンドウ

/// 他のアプリを前に出さずに（フォーカスを奪わずに）入力できるパネル
final class MemoPanel: NSPanel {
    weak var controller: MemoController?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// このアプリにはメニューバーの「編集」メニューがないので、⌘C / ⌘V などをここで処理する
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.type == .keyDown, flags.contains(.command) {
            let app = NSApp.delegate as? AppDelegate
            let key = (event.charactersIgnoringModifiers ?? "").lowercased()
            switch key {
            case "x": return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: self)
            case "c": return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: self)
            case "v": return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self)
            case "a": return NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: self)
            case "z":
                let action = flags.contains(.shift) ? Selector(("redo:")) : Selector(("undo:"))
                return NSApp.sendAction(action, to: nil, from: self)
            case "+", "=", ";":
                // ⌘+ で文字を大きく（日本語キーボードの ⌘; / ⌘⇧; も）
                app?.fontBigger(nil)
                return true
            case "-":
                app?.fontSmaller(nil)
                return true
            case "0":
                app?.fontReset(nil)
                return true
            case "e":
                // ⌘E で 編集 ⇄ プレビュー（このメモだけ）
                controller?.toggleMode()
                return true
            case "n":
                // ⌘N で新しいメモ
                app?.newMemo(nil)
                return true
            case "w":
                controller?.hide()
                return true
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - メモ1枚分

final class MemoController: NSObject, NSTextViewDelegate, NSWindowDelegate, WKNavigationDelegate {
    let id: String
    let fileURL: URL
    let autosaveName: String
    var previewMode: Bool
    var isOpen = false
    weak var app: AppDelegate?

    let panel: MemoPanel
    let textScroll: NSScrollView
    let textView: NSTextView
    let webView: WKWebView
    let modeControl: NSSegmentedControl
    let followCheck: NSButton
    let onTopCheck: NSButton

    init(id: String, fileURL: URL, previewMode: Bool, autosaveName: String, app: AppDelegate) {
        self.id = id
        self.fileURL = fileURL
        self.previewMode = previewMode
        self.autosaveName = autosaveName

        let rect = NSRect(x: 0, y: 0, width: 380, height: 300)
        panel = MemoPanel(contentRect: rect,
                          styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                          backing: .buffered,
                          defer: false)

        // 文字を書く場所
        let scroll = NSTextView.scrollableTextView()
        textScroll = scroll
        textView = (scroll.documentView as? NSTextView) ?? NSTextView()

        // プレビュー（Markdown を見やすく表示する）
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        webView = WKWebView(frame: .zero, configuration: config)

        // 編集 ⇄ プレビューの切り替えと、下のスイッチ
        modeControl = NSSegmentedControl(labels: ["編集", "プレビュー"], trackingMode: .selectOne,
                                         target: nil, action: nil)
        followCheck = NSButton(checkboxWithTitle: "常についてくる", target: nil, action: nil)
        onTopCheck = NSButton(checkboxWithTitle: "常に前面", target: nil, action: nil)

        super.init()
        self.app = app
        buildWindow(rect: rect)
    }

    func buildWindow(rect: NSRect) {
        panel.controller = self
        panel.title = "メモ"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false        // 他のアプリを使っていても消えない
        panel.becomesKeyOnlyIfNeeded = false
        panel.minSize = NSSize(width: 360, height: 140)
        panel.delegate = self

        textScroll.translatesAutoresizingMaskIntoConstraints = false
        textScroll.hasVerticalScroller = true
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.string = load()
        textView.delegate = self
        highlightNow()

        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.navigationDelegate = self
        webView.isHidden = true

        modeControl.target = self
        modeControl.action = #selector(modeChanged(_:))
        modeControl.controlSize = .small
        modeControl.font = NSFont.systemFont(ofSize: 11)
        modeControl.toolTip = "⌘E でも切り替えられます"

        // 下のスイッチはすべてのメモ共通の設定
        followCheck.target = app
        followCheck.action = #selector(AppDelegate.toggleFollow(_:))
        onTopCheck.target = app
        onTopCheck.action = #selector(AppDelegate.toggleOnTop(_:))
        followCheck.font = NSFont.systemFont(ofSize: 12)
        onTopCheck.font = NSFont.systemFont(ofSize: 12)

        let spacer = NSView()
        spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let bar = NSStackView(views: [modeControl, spacer, followCheck, onTopCheck])
        bar.orientation = .horizontal
        bar.distribution = .fill
        bar.spacing = 12
        bar.edgeInsets = NSEdgeInsets(top: 4, left: 10, bottom: 6, right: 10)
        bar.translatesAutoresizingMaskIntoConstraints = false

        let content = NSView(frame: rect)
        content.addSubview(textScroll)
        content.addSubview(webView)
        content.addSubview(bar)
        NSLayoutConstraint.activate([
            textScroll.topAnchor.constraint(equalTo: content.topAnchor),
            textScroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            textScroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            textScroll.bottomAnchor.constraint(equalTo: bar.topAnchor),
            webView.topAnchor.constraint(equalTo: content.topAnchor),
            webView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: bar.topAnchor),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        panel.contentView = content

        // 位置と大きさをメモごとに覚える
        _ = panel.setFrameAutosaveName(autosaveName)
        if !panel.setFrameUsingName(autosaveName) {
            panel.center()
        }
        if panel.frame.width < panel.minSize.width {
            var frame = panel.frame
            frame.size.width = panel.minSize.width
            panel.setFrame(frame, display: false)
        }
        updateTitle()
    }

    // MARK: 表示・非表示

    func show() {
        isOpen = true
        panel.orderFrontRegardless()
        panel.makeKey()
        applyMode()
        app?.saveIndex()
    }

    func hide() {
        saveNow()
        isOpen = false
        panel.orderOut(nil)
        app?.saveIndex()
    }

    // 赤い×ボタンは「隠す」だけ（メニューバーの「メモの一覧」からまた出せる）
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hide()
        return false
    }

    func windowDidBecomeKey(_ notification: Notification) {
        app?.lastActive = self
    }

    // MARK: 設定を反映する

    func applyWindowSettings(follow: Bool, onTop: Bool) {
        if follow {
            // すべてのデスクトップ（操作スペース）と、他のアプリのフルスクリーンにも表示する
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        } else {
            // 今いるデスクトップにとどまる
            panel.collectionBehavior = [.ignoresCycle]
        }
        // 常に前面: 他のアプリの「前面に固定」ウィンドウよりも上に出す
        panel.level = onTop ? .statusBar : .normal
        followCheck.state = follow ? .on : .off
        onTopCheck.state = onTop ? .on : .off
        if panel.isVisible { panel.orderFrontRegardless() }
    }

    func applyFont(_ size: CGFloat) {
        textView.font = NSFont.systemFont(ofSize: size)
        if previewMode {
            reloadPreview()
        }
    }

    // MARK: 編集 ⇄ プレビュー

    func toggleMode() {
        previewMode = !previewMode
        applyMode()
        app?.saveIndex()
    }

    @objc func modeChanged(_ sender: NSSegmentedControl) {
        previewMode = sender.selectedSegment == 1
        applyMode()
        app?.saveIndex()
    }

    func applyMode() {
        if previewMode {
            saveNow()
            reloadPreview()
            textScroll.isHidden = true
            webView.isHidden = false
            _ = panel.makeFirstResponder(webView)
        } else {
            webView.isHidden = true
            textScroll.isHidden = false
            _ = panel.makeFirstResponder(textView)
        }
        modeControl.selectedSegment = previewMode ? 1 : 0
    }

    @objc func reloadPreview() {
        let size = app?.fontSize ?? defaultFontSize
        let html = Markdown.page(body: Markdown.toHTML(textView.string), fontSize: size)
        webView.loadHTMLString(html, baseURL: nil)
    }

    /// プレビューのリンク: チェックボックスなら済み / 未完了を切り替え、それ以外はいつものブラウザで開く
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
            if url.scheme == Markdown.taskScheme {
                let number = url.absoluteString.dropFirst(Markdown.taskScheme.count + 1)
                if let index = Int(number) {
                    toggleTask(index: index)
                }
            } else {
                NSWorkspace.shared.open(url)
            }
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    // MARK: プレビューのチェックボックス

    /// チェック項目の行（引用の中も含む）。かっこの中の 1 文字を取り出す
    static let taskLineRegex = try! NSRegularExpression(
        pattern: "^(?:[ \\t]*>[ \\t]?)*[ \\t]*(?:[-*+]|\\d+[.)])[ \\t]+\\[([ xX])\\](?:[ \\t]|$)")

    /// 上から index 番目のチェック項目の [ ] と [x] を入れ替えて保存する（⌘Z で戻せる）
    func toggleTask(index: Int) {
        let ns = textView.string as NSString
        var position = 0
        var count = 0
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
            guard let match = MemoController.taskLineRegex.firstMatch(
                in: line, range: NSRange(location: 0, length: lineNS.length)) else { continue }
            if count == index {
                let mark = match.range(at: 1)
                let replacement = lineNS.substring(with: mark) == " " ? "x" : " "
                let target = NSRange(location: lineRange.location + mark.location, length: 1)
                let selection = textView.selectedRange()
                MarkdownEditing.replace(textView, target, with: replacement, select: selection)
                saveNow()
                reloadPreviewKeepingScroll()
                return
            }
            count += 1
        }
    }

    /// 表示し直しても、見ていた位置にとどまる
    var pendingScrollY: Double?

    func reloadPreviewKeepingScroll() {
        webView.evaluateJavaScript("window.scrollY") { [weak self] result, _ in
            guard let self = self else { return }
            self.pendingScrollY = (result as? NSNumber)?.doubleValue
            self.reloadPreview()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        if let y = pendingScrollY {
            pendingScrollY = nil
            webView.evaluateJavaScript("window.scrollTo(0, \(y))", completionHandler: nil)
        }
    }

    // MARK: タイトル（1行目から作る）

    var title: String {
        for raw in textView.string.components(separatedBy: "\n") {
            var t = raw.trimmingCharacters(in: .whitespaces)
            while let first = t.first, "#>-*+".contains(first) {
                t.removeFirst()
            }
            t = t.trimmingCharacters(in: .whitespaces)
            let lower = t.lowercased()
            if lower.hasPrefix("[ ]") || lower.hasPrefix("[x]") {
                t = String(t.dropFirst(3)).trimmingCharacters(in: .whitespaces)
            }
            if !t.isEmpty {
                return t.count > 30 ? String(t.prefix(30)) + "…" : t
            }
        }
        return "（空のメモ）"
    }

    func updateTitle() {
        panel.title = title
    }

    // MARK: 入力

    /// Enter / Tab / Shift+Tab を Markdown 入力補助に回す（MarkdownEditing.swift）
    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard app?.markdownAssist ?? true else { return false }
        switch commandSelector {
        case #selector(NSResponder.insertNewline(_:)):
            return MarkdownEditing.handleNewline(in: textView)
        case #selector(NSResponder.insertTab(_:)):
            return MarkdownEditing.shiftLines(in: textView, outdent: false)
        case #selector(NSResponder.insertBacktab(_:)):
            return MarkdownEditing.shiftLines(in: textView, outdent: true)
        default:
            return false
        }
    }

    // MARK: 色分け

    /// 入力のたびに色分けし直すと重いので、手が止まった少しあとにまとめて行う
    func scheduleHighlight() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(highlightNow), object: nil)
        perform(#selector(highlightNow), with: nil, afterDelay: 0.15)
    }

    @objc func highlightNow() {
        // 日本語入力の変換中は触らず、確定してから色を付ける
        if textView.hasMarkedText() {
            scheduleHighlight()
            return
        }
        if app?.syntaxColors ?? true {
            MarkdownHighlighter.apply(to: textView)
        } else {
            MarkdownHighlighter.clear(textView)
        }
    }

    func textDidChange(_ notification: Notification) {
        updateTitle()
        scheduleHighlight()
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(saveNow), object: nil)
        perform(#selector(saveNow), with: nil, afterDelay: 0.5)
    }

    // MARK: 保存

    func load() -> String {
        (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
    }

    @objc func saveNow() {
        try? textView.string.write(to: fileURL, atomically: true, encoding: .utf8)
    }

    func cancelPendingSave() {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(saveNow), object: nil)
    }
}

// MARK: - アプリ本体

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    var memos: [MemoController] = []
    weak var lastActive: MemoController?

    var statusItem: NSStatusItem!
    var listMenu: NSMenu!
    var deleteMenu: NSMenu!
    var followItem: NSMenuItem!
    var screenItem: NSMenuItem!
    var onTopItem: NSMenuItem!
    var assistItem: NSMenuItem!
    var colorsItem: NSMenuItem!

    var screenTimer: Timer?
    let defaults = UserDefaults.standard

    // 設定（Mac を再起動しても残る。すべてのメモ共通）
    var follow: Bool {
        get { defaults.bool(forKey: Keys.follow) }
        set { defaults.set(newValue, forKey: Keys.follow) }
    }
    var onTop: Bool {
        get { defaults.bool(forKey: Keys.onTop) }
        set { defaults.set(newValue, forKey: Keys.onTop) }
    }
    var followScreen: Bool {
        get { defaults.bool(forKey: Keys.followScreen) }
        set { defaults.set(newValue, forKey: Keys.followScreen) }
    }
    var markdownAssist: Bool {
        get { defaults.bool(forKey: Keys.markdownAssist) }
        set { defaults.set(newValue, forKey: Keys.markdownAssist) }
    }
    var syntaxColors: Bool {
        get { defaults.bool(forKey: Keys.syntaxColors) }
        set { defaults.set(newValue, forKey: Keys.syntaxColors) }
    }
    var fontSize: CGFloat {
        get { CGFloat(defaults.double(forKey: Keys.fontSize)) }
        set { defaults.set(Double(newValue), forKey: Keys.fontSize) }
    }

    /// 保存先: ~/Library/Application Support/FloatingMemo/
    lazy var saveDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("FloatingMemo", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    /// メモ1枚ずつの保存先: ~/Library/Application Support/FloatingMemo/memos/（id）.md
    lazy var memosDir: URL = {
        let dir = saveDir.appendingPathComponent("memos", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    func applicationDidFinishLaunching(_ notification: Notification) {
        defaults.register(defaults: [
            Keys.follow: true,
            Keys.onTop: true,
            Keys.followScreen: true,
            Keys.fontSize: Double(defaultFontSize),
            Keys.markdownAssist: true,
            Keys.syntaxColors: true,
            Keys.previewMode: false,
        ])
        buildStatusItem()
        loadMemos()
        applySettings()

        let toOpen = memos.filter { $0.isOpen }
        if toOpen.isEmpty {
            memos.first?.show()
        } else {
            toOpen.forEach { $0.show() }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        memos.forEach { $0.saveNow() }
        saveIndex()
    }

    // MARK: メモの読み込み・一覧の保存

    func fileURL(for id: String) -> URL {
        memosDir.appendingPathComponent(id + ".md")
    }

    func loadMemos() {
        let saved = defaults.array(forKey: Keys.memos) as? [[String: Any]] ?? []
        for entry in saved {
            guard let id = entry["id"] as? String else { continue }
            let preview = entry["preview"] as? Bool ?? false
            let frameName = entry["frame"] as? String ?? "FloatingMemoPanel-\(id)"
            let memo = makeMemo(id: id, preview: preview, autosaveName: frameName)
            memo.isOpen = entry["open"] as? Bool ?? true
        }

        if memos.isEmpty {
            // はじめて、または前のバージョンから: memo.md（なければ memo.txt）を1枚目のメモに引き継ぐ。
            // 元のファイルはそのまま残す
            let id = UUID().uuidString
            let oldMD = saveDir.appendingPathComponent("memo.md")
            let oldTXT = saveDir.appendingPathComponent("memo.txt")
            let text = (try? String(contentsOf: oldMD, encoding: .utf8))
                ?? (try? String(contentsOf: oldTXT, encoding: .utf8))
                ?? ""
            try? text.write(to: fileURL(for: id), atomically: true, encoding: .utf8)
            let memo = makeMemo(id: id, preview: defaults.bool(forKey: Keys.previewMode),
                                autosaveName: "FloatingMemoPanel")
            memo.isOpen = true
        }
        saveIndex()
    }

    @discardableResult
    func makeMemo(id: String, preview: Bool, autosaveName: String) -> MemoController {
        let memo = MemoController(id: id, fileURL: fileURL(for: id), previewMode: preview,
                                  autosaveName: autosaveName, app: self)
        memo.applyWindowSettings(follow: follow, onTop: onTop)
        memo.applyFont(fontSize)
        memos.append(memo)
        return memo
    }

    func saveIndex() {
        let entries: [[String: Any]] = memos.map { memo -> [String: Any] in
            ["id": memo.id, "open": memo.isOpen, "preview": memo.previewMode, "frame": memo.autosaveName]
        }
        defaults.set(entries, forKey: Keys.memos)
    }

    // MARK: 新しいメモ・表示・削除

    @objc func newMemo(_ sender: Any?) {
        let base = lastActive ?? memos.last(where: { $0.panel.isVisible })
        let id = UUID().uuidString
        try? "".write(to: fileURL(for: id), atomically: true, encoding: .utf8)
        let memo = makeMemo(id: id, preview: false, autosaveName: "FloatingMemoPanel-\(id)")
        // 今のメモから少し右下にずらして出す
        if let base = base {
            var frame = base.panel.frame
            frame.origin.x += 28
            frame.origin.y -= 28
            memo.panel.setFrame(frame, display: false)
        }
        memo.show()
    }

    @objc func showMemo(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let memo = memos.first(where: { $0.id == id }) else { return }
        memo.show()
    }

    @objc func showAll(_ sender: Any?) {
        memos.forEach { $0.show() }
    }

    @objc func hideAll(_ sender: Any?) {
        memos.forEach { $0.hide() }
    }

    @objc func deleteMemo(_ sender: NSMenuItem) {
        guard memos.count > 1,
              let id = sender.representedObject as? String,
              let memo = memos.first(where: { $0.id == id }) else { return }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "「\(memo.title)」を削除しますか？"
        alert.informativeText = "メモの中身も消え、元に戻せません。"
        alert.addButton(withTitle: "削除")
        alert.addButton(withTitle: "キャンセル")
        // 前面に固定したメモより上に出す
        alert.window.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        memo.cancelPendingSave()
        memo.panel.orderOut(nil)
        memo.panel.delegate = nil
        try? FileManager.default.removeItem(at: memo.fileURL)
        memos.removeAll { $0 === memo }
        if lastActive === memo { lastActive = nil }
        saveIndex()
    }

    // MARK: メニューバーのアイコン

    func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            if let image = NSImage(systemSymbolName: "note.text", accessibilityDescription: "メモ") {
                image.isTemplate = true
                button.image = image
            } else {
                button.title = "メモ"
            }
        }

        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.delegate = self
        listMenu = NSMenu()
        listMenu.autoenablesItems = false
        deleteMenu = NSMenu()
        deleteMenu.autoenablesItems = false

        let newItem = NSMenuItem(title: "新しいメモ（⌘N）", action: #selector(newMemo(_:)), keyEquivalent: "")
        let listItem = NSMenuItem(title: "メモの一覧", action: nil, keyEquivalent: "")
        listItem.submenu = listMenu
        let showAllItem = NSMenuItem(title: "すべて表示", action: #selector(showAll(_:)), keyEquivalent: "")
        let hideAllItem = NSMenuItem(title: "すべて隠す", action: #selector(hideAll(_:)), keyEquivalent: "")
        assistItem = NSMenuItem(title: "Markdownの入力補助（箇条書きを続けるなど）", action: #selector(toggleAssist(_:)), keyEquivalent: "")
        colorsItem = NSMenuItem(title: "編集画面の色分け", action: #selector(toggleColors(_:)), keyEquivalent: "")
        followItem = NSMenuItem(title: "常についてくる（全デスクトップ・フルスクリーン）", action: #selector(toggleFollow(_:)), keyEquivalent: "")
        screenItem = NSMenuItem(title: "マウスのある画面へ移動する", action: #selector(toggleFollowScreen(_:)), keyEquivalent: "")
        screenItem.indentationLevel = 1
        onTopItem = NSMenuItem(title: "常に前面に表示", action: #selector(toggleOnTop(_:)), keyEquivalent: "")
        let bigger = NSMenuItem(title: "文字を大きく（⌘+）", action: #selector(fontBigger(_:)), keyEquivalent: "")
        let smaller = NSMenuItem(title: "文字を小さく（⌘−）", action: #selector(fontSmaller(_:)), keyEquivalent: "")
        let resetFont = NSMenuItem(title: "文字の大きさを戻す（⌘0）", action: #selector(fontReset(_:)), keyEquivalent: "")
        let deleteItem = NSMenuItem(title: "メモを削除", action: nil, keyEquivalent: "")
        deleteItem.submenu = deleteMenu
        let openFolder = NSMenuItem(title: "保存場所を開く", action: #selector(openSaveFolder(_:)), keyEquivalent: "")
        let quit = NSMenuItem(title: "終了", action: #selector(quitApp(_:)), keyEquivalent: "q")

        let groups: [[NSMenuItem]] = [
            [newItem, listItem, showAllItem, hideAllItem],
            [assistItem, colorsItem],
            [followItem, screenItem, onTopItem],
            [bigger, smaller, resetFont],
            [deleteItem, openFolder, quit],
        ]
        for (index, group) in groups.enumerated() {
            if index > 0 { menu.addItem(NSMenuItem.separator()) }
            for item in group {
                if item.submenu == nil { item.target = self }
                item.isEnabled = true
                menu.addItem(item)
            }
        }
        statusItem.menu = menu
    }

    /// メニューを開くたびに、メモの一覧と削除の一覧を作り直す
    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === statusItem.menu else { return }
        listMenu.removeAllItems()
        deleteMenu.removeAllItems()
        for memo in memos {
            let show = NSMenuItem(title: memo.title, action: #selector(showMemo(_:)), keyEquivalent: "")
            show.target = self
            show.representedObject = memo.id
            show.state = memo.panel.isVisible ? .on : .off
            show.isEnabled = true
            listMenu.addItem(show)

            let delete = NSMenuItem(title: memo.title + "…", action: #selector(deleteMemo(_:)), keyEquivalent: "")
            delete.target = self
            delete.representedObject = memo.id
            delete.isEnabled = memos.count > 1   // 最後の1枚は削除しない
            deleteMenu.addItem(delete)
        }
        updateControls()
    }

    // MARK: 設定を反映する

    func applySettings() {
        for memo in memos {
            memo.applyWindowSettings(follow: follow, onTop: onTop)
        }
        if follow && followScreen {
            startScreenTimer()
        } else {
            stopScreenTimer()
        }
        updateControls()
    }

    func updateControls() {
        followItem?.state = follow ? .on : .off
        onTopItem?.state = onTop ? .on : .off
        screenItem?.state = followScreen ? .on : .off
        screenItem?.isEnabled = follow
        assistItem?.state = markdownAssist ? .on : .off
        colorsItem?.state = syntaxColors ? .on : .off
    }

    // MARK: ボタン・メニューの動作

    @objc func toggleFollow(_ sender: Any?) {
        follow = !follow
        applySettings()
    }

    @objc func toggleOnTop(_ sender: Any?) {
        onTop = !onTop
        applySettings()
    }

    @objc func toggleFollowScreen(_ sender: Any?) {
        followScreen = !followScreen
        applySettings()
    }

    @objc func toggleAssist(_ sender: Any?) {
        markdownAssist = !markdownAssist
        updateControls()
    }

    @objc func toggleColors(_ sender: Any?) {
        syntaxColors = !syntaxColors
        memos.forEach { $0.highlightNow() }
        updateControls()
    }

    @objc func fontBigger(_ sender: Any?) { setFont(fontSize + 2) }
    @objc func fontSmaller(_ sender: Any?) { setFont(fontSize - 2) }
    @objc func fontReset(_ sender: Any?) { setFont(defaultFontSize) }

    func setFont(_ size: CGFloat) {
        fontSize = min(max(size, 10), 40)
        memos.forEach { $0.applyFont(fontSize) }
    }

    @objc func openSaveFolder(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting([memosDir])
    }

    @objc func quitApp(_ sender: Any?) {
        memos.forEach { $0.saveNow() }
        saveIndex()
        NSApp.terminate(nil)
    }

    // MARK: 画面（ディスプレイ）をまたいでついてくる

    func startScreenTimer() {
        guard screenTimer == nil else { return }
        let timer = Timer(timeInterval: 0.5, target: self, selector: #selector(checkScreen), userInfo: nil, repeats: true)
        RunLoop.main.add(timer, forMode: .common)
        screenTimer = timer
    }

    func stopScreenTimer() {
        screenTimer?.invalidate()
        screenTimer = nil
    }

    /// マウスが別のディスプレイに移ったら、表示中のメモも同じ位置関係でそちらへ移す
    @objc func checkScreen() {
        if NSEvent.pressedMouseButtons != 0 { return }   // ドラッグ中は動かさない
        let mouse = NSEvent.mouseLocation
        guard let target = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) else { return }

        for memo in memos where memo.panel.isVisible {
            guard let current = memo.panel.screen, target != current else { continue }
            let from = current.visibleFrame
            let to = target.visibleFrame
            var frame = memo.panel.frame
            frame.size.width = min(frame.width, to.width)
            frame.size.height = min(frame.height, to.height)
            let rx = clamp01((frame.minX - from.minX) / max(from.width - frame.width, 1))
            let ry = clamp01((frame.minY - from.minY) / max(from.height - frame.height, 1))
            frame.origin.x = to.minX + rx * max(to.width - frame.width, 0)
            frame.origin.y = to.minY + ry * max(to.height - frame.height, 0)
            memo.panel.setFrame(frame, display: true)
        }
    }
}

// MARK: - 起動

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // Dock に出さず、メニューバーだけに出す
app.run()
