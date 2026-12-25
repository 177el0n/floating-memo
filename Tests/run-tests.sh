#!/bin/bash
# テストを実行する（Mac のターミナルで: bash Tests/run-tests.sh）
# アプリ本体（main.swift）は使わず、Markdown の変換・入力補助・色分けのファイルとテストだけをコンパイルする。
set -euo pipefail
cd "$(dirname "$0")/.."

mkdir -p ./.build-tests
echo "テストをコンパイルしています…"
swiftc -o ./.build-tests/run-tests \
  Markdown.swift MarkdownEditing.swift MarkdownHighlighter.swift Tests/main.swift \
  -framework AppKit
echo "テストを実行しています…"
./.build-tests/run-tests
