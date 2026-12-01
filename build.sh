#!/bin/sh
# Builds JuiceBar.app with plain swiftc (no Xcode project needed).
set -e
cd "$(dirname "$0")"
mkdir -p JuiceBar.app/Contents/MacOS
swiftc -parse-as-library -O Core.swift Settings.swift Icon.swift Motion.swift Panel.swift SettingsPages.swift MainWindow.swift main.swift \
  -o JuiceBar.app/Contents/MacOS/JuiceBar
codesign -s - --force JuiceBar.app
echo "Built JuiceBar.app"
