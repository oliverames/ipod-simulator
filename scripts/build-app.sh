#!/bin/bash
# Builds "iPod Simulator.app" into .build, signed for this Mac only. VERSION and BUILD set the version numbers.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build ${JOBS:+-j "$JOBS"} -c release --product iPodSimulator
bin="$(swift build -c release --show-bin-path)/iPodSimulator"
app="$PWD/.build/iPod Simulator.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp LICENSE "$app/Contents/Resources/LICENSE"
xcrun actool "$PWD/Resources/AppIcon.icon" --compile "$app/Contents/Resources" --platform macosx --minimum-deployment-target 27.0 \
    --app-icon AppIcon --output-partial-info-plist "$PWD/.build/icon.plist" >/dev/null
cp "$bin" "$app/Contents/MacOS/iPodSimulator"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>iPod Simulator</string>
    <key>CFBundleIdentifier</key><string>com.oliverames.ipodsimulator</string>
    <key>CFBundleExecutable</key><string>iPodSimulator</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIconName</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>${VERSION:-0.1}</string>
    <key>CFBundleVersion</key><string>${BUILD:-1}</string>
    <key>LSMinimumSystemVersion</key><string>27.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAppleMusicUsageDescription</key><string>To copy songs and album covers from your music to your iPod. Your files are never changed.</string>
    <key>NSAppleEventsUsageDescription</key><string>To get album covers from the Music app for your iPod. Nothing is played or changed.</string>
    <key>NSDocumentsFolderUsageDescription</key><string>To copy music and games from the folders you choose to your iPod.</string>
    <key>NSDownloadsFolderUsageDescription</key><string>To copy music and games from the folders you choose to your iPod.</string>
    <key>NSDesktopFolderUsageDescription</key><string>To copy from the folders you choose, and to save screenshots.</string>
    <key>NSRemovableVolumesUsageDescription</key><string>To add games to an iPod you connect, and to copy from the folders you choose.</string>
    <key>NSNetworkVolumesUsageDescription</key><string>To copy music and games from the folders you choose to your iPod.</string>
    <key>NSAppTransportSecurity</key>
    <dict>
        <key>NSExceptionDomains</key>
        <dict>
            <key>appldnld.apple.com</key>
            <dict><key>NSExceptionAllowsInsecureHTTPLoads</key><true/></dict>
        </dict>
    </dict>
</dict>
</plist>
PLIST
# A steady signature lets the Mac remember the folders it was allowed to open. Without one it asks after every build.
identity=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Apple Development/ {print $2; exit}')}
codesign --force ${SIGN_FLAGS:-} --sign "${identity:--}" "$app"
echo "$app"
