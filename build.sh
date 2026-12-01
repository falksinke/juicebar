#!/bin/sh
# Builds JuiceBar.app with plain swiftc (no Xcode project needed) plus the juicesearch Rust library.
set -e
cd "$(dirname "$0")"
cargo build --release --quiet --manifest-path search/Cargo.toml
mkdir -p JuiceBar.app/Contents/MacOS
swiftc -parse-as-library -O \
  -import-objc-header search/juicesearch.h -Lsearch/target/release -ljuicesearch -lsqlite3 \
  TrashBrowser*.swift GitMaintenance*.swift DriveWarnings.swift LocalFolders*.swift Offline*.swift DriveCommand.swift FinderActions.swift Core.swift Settings.swift Search.swift DriveIcon.swift GitSpeedup.swift DeveloperPage.swift AgentInstructions.swift S3Console.swift Typography.swift Explain.swift Icon.swift Motion.swift Panel.swift SettingsPages.swift MainWindow.swift Badge*.swift S3Cost*.swift main.swift \
  -o JuiceBar.app/Contents/MacOS/JuiceBar
mkdir -p JuiceBar.app/Contents/Resources
cp juicebar-clone AppIcon.icns VolumeIcon.icns Inter.ttf JuiceBar.app/Contents/Resources/
extension="JuiceBar.app/Contents/PlugIns/JuiceBarFinder.appex"
mkdir -p "$extension/Contents/MacOS"
cp Finder/Info.plist "$extension/Contents/Info.plist"
swiftc -parse-as-library -O -application-extension -emit-executable \
  -module-name JuiceBarFinder -framework FinderSync -framework AppKit \
  -Xlinker -e -Xlinker _NSExtensionMain \
  BadgeShared.swift Finder/FinderSync.swift \
  -o "$extension/Contents/MacOS/JuiceBarFinder"
codesign -s - --force --entitlements Finder/Finder.entitlements "$extension"
codesign -s - --force JuiceBar.app
echo "Built JuiceBar.app"

# ./build.sh --install also copies the app to /Applications and (re)starts it from there.
if [ "$1" = "--install" ]; then
  pkill -x JuiceBar 2>/dev/null && sleep 1
  rm -rf /Applications/JuiceBar.app
  ditto JuiceBar.app /Applications/JuiceBar.app
  open /Applications/JuiceBar.app
  echo "Installed /Applications/JuiceBar.app"
fi
