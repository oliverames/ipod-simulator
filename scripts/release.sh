#!/bin/bash
# Makes a notarized disk image in .build/release-files: VERSION="1.0 Beta 1" BUILD=6 scripts/release.sh
# Needs a Developer ID certificate, and a notarytool keychain profile named in NOTARY_PROFILE.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${VERSION:?Set VERSION}" "${BUILD:?Set BUILD}"
[ -z "$(git status --porcelain)" ] || { echo "Commit first, so the release matches a commit." >&2; exit 1; }
profile=(--keychain-profile "${NOTARY_PROFILE:-notarytool-profile}")
xcrun notarytool history "${profile[@]}" >/dev/null
identity=${SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/Developer ID Application/ {print $2; exit}')}
[ -n "$identity" ] || { echo "No Developer ID certificate." >&2; exit 1; }

VERSION=$VERSION BUILD=$BUILD SIGN_IDENTITY=$identity \
    SIGN_FLAGS="--options runtime --timestamp --entitlements Resources/iPodSimulator.entitlements" scripts/build-app.sh
out=.build/release-files
rm -rf "$out"
mkdir -p "$out/disk"
cp -R ".build/iPod Simulator.app" "$out/disk/"
ln -s /Applications "$out/disk/Applications"

ditto -c -k --keepParent "$out/disk/iPod Simulator.app" "$out/app.zip"
xcrun notarytool submit "$out/app.zip" "${profile[@]}" --wait
xcrun stapler staple "$out/disk/iPod Simulator.app"
dmg="$out/iPod-Simulator-${VERSION// /-}.dmg"
hdiutil create -quiet -volname "iPod Simulator" -srcfolder "$out/disk" -format UDZO "$dmg"
codesign --sign "$identity" --timestamp "$dmg"
xcrun notarytool submit "$dmg" "${profile[@]}" --wait
xcrun stapler staple "$dmg"
spctl --assess --type open --context context:primary-signature --verbose "$dmg"
spctl --assess --type execute --verbose "$out/disk/iPod Simulator.app"
(cd "$out" && shasum -a 256 "$(basename "$dmg")" > "$(basename "$dmg").sha256")
echo "$dmg"
