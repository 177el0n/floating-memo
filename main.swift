// FloatingMemo — どのデスクトップ・フルスクリーンにもついてくる、前面固定できるメモ
// Markdown で書いて、プレビューで見られます（Markdown の変換は Markdown.swift）。
// ビルド方法は README.md / build.sh を見てください。

import AppKit
import WebKit

// MARK: - 設定の名前

enum Keys {
    static let follow = "followAllSpaces"       // 常についてくる（全デスクトップ・フルスクリーン）
    static let onTop = "alwaysOnTop"            // 常に前面
    static let followScreen = "followMouseScreen" // マウスのある画面（ディスプレイ）へ移動
    static let fontSize = "fontSize"
    static let previewMode = "previewMode"      // プレビュー表示中かどうか
    static let markdownAssist = "markdownAssist" // 編集中の Markdown 入力補助
}

let defaultFontSize: CGFloat = 15

func clamp01(_ v: CGFloat) -> CGFloat { min(max(v, 0), 1) }

// MARK: - メモのウィンドウ

/// 他のアプリを前に出さずに（フォーカスを奪わずに）入力できるパネル
final class MemoPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// ピンチや ⌘+スクロールがここまで届いたときの予備（ふだんは AppDelegate の監視で先に処理される）
    override func sendEvent(_ event: NSEvent) {
        if let app = NSApp.delegate as? AppDelegate, app.handleZoomEvent(event) {
            return
        }
        super.sendEvent(event)
    }

    /// このアプリにはメニューバーの「編集」メニューがないので、⌘C / ⌘V などをここで処理する
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.type == .keyDown, flags.contains(.command) {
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
                return NSApp.sendAction(#selector(AppDelegate.fontBigger(_:)), to: NSApp.delegate, from: self)
            case "-":
                return NSApp.sendAction(#selector(AppDelegate.fontSmaller(_:)), to: NSApp.delegate, from: self)
            case "0":
                return NSApp.sendAction(#selector(AppDelegate.fontReset(_:)), to: NSApp.delegate, from: self)
            case "e":
                // ⌘E で 編集 ⇄ プレビュー
                return NSApp.sendAction(#selector(AppDelegate.toggleMode(_:)), to: NSApp.delegate, from: self)
            case "w":
                orderOut(nil)
                return true
            default:
                break
            }
        }
        return super.performKeyEquivalent(with: event)
    }
}

// MARK: - アプリ本体

final class AppDelegate: NSObject, NSApplicationDelegate, NSTextViewDelegate, NSWindowDelegate, NSMenuDelegate, WKNavigationDelegate {
    var panel: MemoPanel!
    var textView: NSTextView!
    var textScroll: NSScrollView!
    var webView: WKWebView!
    var modeControl: NSSegmentedControl!
    var statusItem: NSStatusItem!
    var previewItem: NSMenuItem!
    var assistItem: NSMenuItem!

    var showItem: NSMenuItem!
    var followItem: NSMenuItem!
    var screenItem: NSMenuItem!
    var onTopItem: NSMenuItem!
    var followCheck: NSButton!
    var onTopCheck: NSButton!

    var screenTimer: Timer?
    var zoomMonitor: Any?
    var globalPinchMonitor: Any?
    var pinchAmount: CGFloat = 0
    var scrollZoomAmount: CGFloat = 0
    let pinchStep: CGFloat = 0.04      // ピンチの量がこれだけたまるごとに 1 ポイント変える
    let scrollZoomStep: CGFloat = 30   // ⌘+スクロールの量（トラックパッド）
    let defaults = UserDefaults.standard

    // 設定（Mac を再起動しても残る）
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
    var previewMode: Bool {
        get { defaults.bool(forKey: Keys.previewMode) }
        set { defaults.set(newValue, forKey: Keys.previewMode) }
    }
    var markdownAssist: Bool {
        get { defaults.bool(forKey: Keys.markdownAssist) }
        set { defaults.set(newValue, forKey: Keys.markdownAssist) }
    }
    var fontSize: CGFloat {
        get { CGFloat(defaults.double(forKey: Keys.fontSize)) }
        set { defaults.set(Double(newValue), forKey: Keys.fontSize) }
    }

    /// メモの保存先: ~/Library/Application Support/FloatingMemo/memo.md
    lazy var saveDir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("FloatingMemo", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()
    lazy var saveURL: URL = saveDir.appendingPathComponent("memo.md")
    /// 前のバージョンの保存先（あれば最初の1回だけ読み込む）
    lazy var oldSaveURL: URL = saveDir.appendingPathComponent("memo.txt")

    func applicationDidFinishLaunching(_ notification: Notification) {
        defaults.register(defaults: [
            Keys.follow: true,
            Keys.onTop: true,
            Keys.followScreen: true,
            Keys.fontSize: Double(defaultFontSize),
            Keys.markdownAssist: true,
            Keys.previewMode: false,
        ])
        buildPanel()
        buildStatusItem()
        applySettings()
        applyMode()
        installZoomMonitor()
        showPanel()
    }

    func applicationWillTerminate(_ notification: Notification) {
        saveText()
    }

    // MARK: ウィンドウを作る

    func buildPanel() {
        let rect = NSRect(x: 0, y: 0, width: 380, height: 300)
        panel = MemoPanel(contentRect: rect,
                          styleMask: [.titled, .closable, .resizable, .utilityWindow, .nonactivatingPanel],
                          backing: .buffered,
                          defer: false)
        panel.title = "メモ"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false        // 他のアプリを使っていても消えない
        panel.becomesKeyOnlyIfNeeded = false
        panel.minSize = NSSize(width: 360, height: 140)
        panel.delegate = self

        // 文字を書く場所
        let scroll = NSTextView.scrollableTextView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        textScroll = scroll
        textView = scroll.documentView as? NSTextView
        textView.isRichText = false
        textView.allowsUndo = true
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.textContainerInset = NSSize(width: 8, height: 8)
        textView.font = NSFont.systemFont(ofSize: fontSize)
        textView.string = loadText()
        textView.delegate = self

        // プレビュー（Markdown を見やすく表示する）
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        webView = WKWebView(frame: .zero, configuration: config)
        webView.translatesAutoresizingMaskIntoConstraints = false
        webView.navigationDelegate = self
        webView.isHidden = true

        // 編集 ⇄ プレビューの切り替え
        modeControl = NSSegmentedControl(labels: ["編集", "プレビュー"], trackingMode: .selectOne,
                                         target: self, action: #selector(modeChanged(_:)))
        modeControl.controlSize = .small
        modeControl.font = NSFont.systemFont(ofSize: 11)
        modeControl.toolTip = "⌘E でも切り替えられます"

        // 下のスイッチ（メニューバーと同じ設定）
        followCheck = NSButton(checkboxWithTitle: "常についてくる", target: self, action: #selector(toggleFollow(_:)))
        onTopCheck = NSButton(checkboxWithTitle: "常に前面", target: self, action: #selector(toggleOnTop(_:)))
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
        content.addSubview(scroll)
        content.addSubview(webView)
        content.addSubview(bar)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: content.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: bar.topAnchor),
            webView.topAnchor.constraint(equalTo: content.topAnchor),
            webView.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: bar.topAnchor),
            bar.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bar.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        panel.contentView = content

        // 位置と大きさを覚える
        _ = panel.setFrameAutosaveName("FloatingMemoPanel")
        if !panel.setFrameUsingName("FloatingMemoPanel") {
            panel.center()
        }
        // 前のバージョンで小さく保存されていたら、ボタンが収まる幅に広げる
        if panel.frame.width < panel.minSize.width {
            var frame = panel.frame
            frame.size.width = panel.minSize.width
            panel.setFrame(frame, display: false)
        }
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

        showItem = NSMenuItem(title: "メモを隠す", action: #selector(toggleShow(_:)), keyEquivalent: "")
        previewItem = NSMenuItem(title: "プレビューで見る（⌘E）", action: #selector(toggleMode(_:)), keyEquivalent: "")
        followItem = NSMenuItem(title: "常についてくる（全デスクトップ・フルスクリーン）", action: #selector(toggleFollow(_:)), keyEquivalent: "")
        screenItem = NSMenuItem(title: "マウスのある画面へ移動する", action: #selector(toggleFollowScreen(_:)), keyEquivalent: "")
        onTopItem = NSMenuItem(title: "常に前面に表示", action: #selector(toggleOnTop(_:)), keyEquivalent: "")
        screenItem.indentationLevel = 1
        assistItem = NSMenuItem(title: "Markdownの入力補助（箇条書きを続けるなど）", action: #selector(toggleAssist(_:)), keyEquivalent: "")
        let bigger = NSMenuItem(title: "文字を大きく（⌘+）", action: #selector(fontBigger(_:)), keyEquivalent: "")
        let smaller = NSMenuItem(title: "文字を小さく（⌘−）", action: #selector(fontSmaller(_:)), keyEquivalent: "")
        let resetFont = NSMenuItem(title: "文字の大きさを戻す（⌘0）", action: #selector(fontReset(_:)), keyEquivalent: "")
        let openFolder = NSMenuItem(title: "保存場所を開く", action: #selector(openSaveFolder(_:)), keyEquivalent: "")
        let quit = NSMenuItem(title: "終了", action: #selector(quitApp(_:)), keyEquivalent: "q")

        let groups: [[NSMenuItem]] = [
            [showItem, previewItem, assistItem],
            [followItem, screenItem, onTopItem],
            [bigger, smaller, resetFont],
            [openFolder, quit],
        ]
        for (index, group) in groups.enumerated() {
            if index > 0 { menu.addItem(NSMenuItem.separator()) }
            for item in group {
                item.target = self
                item.isEnabled = true
                menu.addItem(item)
            }
        }
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        showItem.title = panel.isVisible ? "メモを隠す" : "メモを表示"
        updateControls()
    }

    // MARK: 設定を反映する

    func applySettings() {
        if follow {
            // すべてのデスクトップ（操作スペース）と、他のアプリのフルスクリーンにも表示する
            panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        } else {
            // 今いるデスクトップにとどまる
            panel.collectionBehavior = [.ignoresCycle]
        }

        // 常に前面: 他のアプリの「前面に固定」ウィンドウよりも上に出す
        panel.level = onTop ? .statusBar : .normal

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
        followCheck?.state = follow ? .on : .off
        onTopCheck?.state = onTop ? .on : .off
        previewItem?.state = previewMode ? .on : .off
        assistItem?.state = markdownAssist ? .on : .off
        modeControl?.selectedSegment = previewMode ? 1 : 0
    }

    // MARK: ボタン・メニューの動作

    @objc func toggleFollow(_ sender: Any?) {
        follow = !follow
        applySettings()
        if panel.isVisible { panel.orderFrontRegardless() }
    }

    @objc func toggleOnTop(_ sender: Any?) {
        onTop = !onTop
        applySettings()
        if panel.isVisible { panel.orderFrontRegardless() }
    }

    @objc func toggleFollowScreen(_ sender: Any?) {
        followScreen = !followScreen
        applySettings()
    }

    @objc func toggleShow(_ sender: Any?) {
        if panel.isVisible {
            saveText()
            panel.orderOut(nil)
        } else {
            showPanel()
        }
    }

    func showPanel() {
        panel.orderFrontRegardless()
        panel.makeKey()
    }

    @objc func fontBigger(_ sender: Any?) { setFont(fontSize + 2) }
    @objc func fontSmaller(_ sender: Any?) { setFont(fontSize - 2) }
    @objc func fontReset(_ sender: Any?) { setFont(defaultFontSize) }

    // MARK: ピンチ・⌘+スクロールで拡大縮小

    /// メモのウィンドウに来たピンチや ⌘+スクロールを、文字やプレビューより先に受け取る
    func installZoomMonitor() {
        zoomMonitor = NSEvent.addLocalMonitorForEvents(matching: [.magnify, .scrollWheel]) { [weak self] event in
            guard let self = self else { return event }
            return self.handleZoomEvent(event) ? nil : event
        }
        // このメモは他のアプリを前面にしたまま使えるようにしているため、
        // ピンチは前面のアプリに届き、メモには届かない。
        // そこで、ピンチの指がメモの上にあるときは、前面のアプリに届いたピンチを見て拡大縮小する。
        globalPinchMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.magnify]) { [weak self] event in
            guard let self = self, self.panel.isVisible,
                  NSMouseInRect(NSEvent.mouseLocation, self.panel.frame, false) else { return }
            self.applyPinch(event)
        }
    }

    func applyPinch(_ event: NSEvent) {
        if event.phase == .began { pinchAmount = 0 }
        pinchAmount += event.magnification
        let steps = (pinchAmount / pinchStep).rounded(.towardZero)
        if steps != 0 {
            pinchAmount -= steps * pinchStep
            setFont(fontSize + steps)
        }
    }

    /// 拡大縮小に使ったら true
    func handleZoomEvent(_ event: NSEvent) -> Bool {
        guard let window = event.window, window === panel else { return false }
        switch event.type {
        case .magnify:
            // トラックパッドで2本指を広げる・つまむ
            applyPinch(event)
            return true
        case .scrollWheel:
            // ⌘ を押しながらスクロール（上・奥へで大きく）。マウスのホイールでも使える
            guard event.modifierFlags.contains(.command) else { return false }
            var delta = event.scrollingDeltaY
            if event.isDirectionInvertedFromDevice { delta = -delta }
            let step: CGFloat = event.hasPreciseScrollingDeltas ? scrollZoomStep : 1
            scrollZoomAmount += delta
            let steps = (scrollZoomAmount / step).rounded(.towardZero)
            if steps != 0 {
                scrollZoomAmount -= steps * step
                setFont(fontSize + steps)
            }
            return true
        default:
            return false
        }
    }

    @objc func toggleAssist(_ sender: Any?) {
        markdownAssist = !markdownAssist
        updateControls()
    }

    func setFont(_ size: CGFloat) {
        fontSize = min(max(size, 10), 40)
        textView.font = NSFont.systemFont(ofSize: fontSize)
        if previewMode {
            // ピンチ中に何度も読み込み直さないよう、少し待ってから表示し直す
            NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(reloadPreview), object: nil)
            perform(#selector(reloadPreview), with: nil, afterDelay: 0.12)
        }
    }

    @objc func openSaveFolder(_ sender: Any?) {
        NSWorkspace.shared.activateFileViewerSelecting([saveURL])
    }

    @objc func quitApp(_ sender: Any?) {
        saveText()
        NSApp.terminate(nil)
    }

    // 赤い×ボタンは「隠す」だけ（メニューバーのアイコンからまた出せる）
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        saveText()
        panel.orderOut(nil)
        return false
    }

    // MARK: 編集 ⇄ プレビュー

    @objc func toggleMode(_ sender: Any?) {
        previewMode = !previewMode
        applyMode()
    }

    @objc func modeChanged(_ sender: NSSegmentedControl) {
        previewMode = sender.selectedSegment == 1
        applyMode()
    }

    func applyMode() {
        if previewMode {
            saveText()
            reloadPreview()
            textScroll.isHidden = true
            webView.isHidden = false
            panel.makeFirstResponder(webView)
        } else {
            webView.isHidden = true
            textScroll.isHidden = false
            panel.makeFirstResponder(textView)
        }
        updateControls()
    }

    @objc func reloadPreview() {
        let html = Markdown.page(body: Markdown.toHTML(textView.string), fontSize: fontSize)
        webView.loadHTMLString(html, baseURL: nil)
    }

    /// プレビューのリンクは、いつものブラウザで開く
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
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

    /// マウスが別のディスプレイに移ったら、メモも同じ位置関係でそちらへ移す
    @objc func checkScreen() {
        guard panel.isVisible else { return }
        if NSEvent.pressedMouseButtons != 0 { return }   // ドラッグ中は動かさない
        let mouse = NSEvent.mouseLocation
        guard let target = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }),
              let current = panel.screen,
              target != current else { return }

        let from = current.visibleFrame
        let to = target.visibleFrame
        var frame = panel.frame
        frame.size.width = min(frame.width, to.width)
        frame.size.height = min(frame.height, to.height)
        let rx = clamp01((frame.minX - from.minX) / max(from.width - frame.width, 1))
        let ry = clamp01((frame.minY - from.minY) / max(from.height - frame.height, 1))
        frame.origin.x = to.minX + rx * max(to.width - frame.width, 0)
        frame.origin.y = to.minY + ry * max(to.height - frame.height, 0)
        panel.setFrame(frame, display: true)
    }

    // MARK: 自動保存

    func loadText() -> String {
        if let text = try? String(contentsOf: saveURL, encoding: .utf8) {
            return text
        }
        // 前のバージョンのメモ（memo.txt）を引き継ぐ。memo.txt はそのまま残す
        return (try? String(contentsOf: oldSaveURL, encoding: .utf8)) ?? ""
    }

    /// Enter / Tab / Shift+Tab を Markdown 入力補助に回す（MarkdownEditing.swift）
    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        guard markdownAssist else { return false }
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

    func textDidChange(_ notification: Notification) {
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(saveText), object: nil)
        perform(#selector(saveText), with: nil, afterDelay: 0.5)
    }

    @objc func saveText() {
        guard let textView = textView else { return }
        try? textView.string.write(to: saveURL, atomically: true, encoding: .utf8)
    }
}

// MARK: - 起動

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)   // Dock に出さず、メニューバーだけに出す
app.run()
