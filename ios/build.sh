#!/bin/sh
# Generates JuiceDrive.xcodeproj with XcodeGen (brew install xcodegen) and, with --simulator,
# builds it for the iOS Simulator as a compile check. Open the project in Xcode to run it on a device.
set -e
cd "$(dirname "$0")"
command -v xcodegen >/dev/null || { echo "Install XcodeGen first: brew install xcodegen"; exit 1; }
xcodegen generate --quiet
echo "Generated ios/JuiceDrive.xcodeproj"
if [ "$1" = "--simulator" ]; then
  xcodebuild -project JuiceDrive.xcodeproj -scheme JuiceDrive -sdk iphonesimulator \
    -destination 'generic/platform=iOS Simulator' -configuration Debug \
    CODE_SIGNING_ALLOWED=NO -quiet build
  echo "Built JuiceDrive for the simulator"
fi
