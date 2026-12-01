#!/bin/sh
# Builds JuiceBar.app with plain swiftc (no Xcode project needed) plus the juicesearch Rust library.
set -e
cd "$(dirname "$0")"
cargo build --release --quiet --manifest-path search/Cargo.toml
mkdir -p JuiceBar.app/Contents/MacOS
swiftc -parse-as-library -O \
  -import-objc-header search/juicesearch.h -Lsearch/target/release -ljuicesearch -lsqlite3 \
  Core.swift Settings.swift Search.swift Explain.swift Icon.swift Motion.swift Panel.swift SettingsPages.swift MainWindow.swift main.swift \
  -o JuiceBar.app/Contents/MacOS/JuiceBar
codesign -s - --force JuiceBar.app
echo "Built JuiceBar.app"
