#!/bin/bash
# FloatingMemo.app を作るスクリプト（Mac のターミナルで実行）
set -euo pipefail
cd "$(dirname "$0")"

if ! command -v swiftc >/dev/null 2>&1; then
  echo "swiftc が見つかりません。先に次のコマンドで開発ツールを入れてください:"
  echo "  xcode-select --install"
  exit 1
fi

echo "1/4 古いアプリを片付けています…"
rm -rf ./FloatingMemo.app
mkdir -p ./FloatingMemo.app/Contents/MacOS

echo "2/4 コンパイルしています…（1分ほどかかることがあります）"
swiftc -O -o ./FloatingMemo.app/Contents/MacOS/FloatingMemo main.swift Markdown.swift MarkdownEditing.swift MarkdownHighlighter.swift -framework AppKit -framework WebKit

echo "3/4 アプリ情報を書き込んでいます…"
cat > ./FloatingMemo.app/Contents/Info.plist <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>FloatingMemo</string>
  <key>CFBundleDisplayName</key><string>FloatingMemo</string>
  <key>CFBundleExecutable</key><string>FloatingMemo</string>
  <key>CFBundleIdentifier</key><string>local.floatingmemo</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>2.1</string>
  <key>CFBundleVersion</key><string>7</string>
  <key>LSMinimumSystemVersion</key><string>11.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

echo "4/4 自分のMac用に署名しています…"
codesign --force --sign - ./FloatingMemo.app

echo ""
echo "できました: $(pwd)/FloatingMemo.app"
echo "起動するには:  open ./FloatingMemo.app"
