#!/usr/bin/env bash
# Builds build/Neuroprod Observer.app (design §10).
#
# Signs with $SIGN_IDENTITY when set, else the first "Developer ID Application" or
# "Apple Development" identity in the keychain, else ad-hoc. macOS ties permission grants to the
# signature: with a real identity they survive rebuilds; ad-hoc builds must be granted again.
set -euo pipefail

cd "$(dirname "$0")/.."
APP="build/Neuroprod Observer.app"
VERSION="$(sed -nE 's/.*static let version = "([^"]+)".*/\1/p' Sources/ObserverCore/ObserverCore.swift)"
: "${VERSION:?could not read ObserverCore.version}"

swift build -c release --product NeuroprodObserver
BIN_DIR="$(swift build -c release --show-bin-path)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN_DIR/NeuroprodObserver" "$APP/Contents/MacOS/NeuroprodObserver"
cp Resources/Info.plist "$APP/Contents/Info.plist"
plutil -insert CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    identity="$SIGN_IDENTITY"
    signed="Signed with $SIGN_IDENTITY (\$SIGN_IDENTITY): permission grants survive rebuilds."
elif line="$(grep -m1 -E '"(Developer ID Application|Apple Development): ' <<<"$(security find-identity -v -p codesigning)")"; then
    # By hash: the keychain can hold several certificates with the same name.
    identity="$(awk '{print $2}' <<<"$line")"
    signed="Signed with $(sed -E 's/^[^"]*"(.*)"$/\1/' <<<"$line") (keychain): permission grants survive rebuilds."
else
    identity="-"
    signed="Signed ad-hoc (no identity found): macOS asks for permissions again after every rebuild."
fi

codesign --force --options runtime --timestamp=none \
    --entitlements Resources/NeuroprodObserver.entitlements \
    --sign "$identity" "$APP"

echo "Built $APP (version $VERSION)"
echo "$signed"
