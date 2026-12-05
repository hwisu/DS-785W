#!/bin/bash
#
# Build the double-clickable bilingual (Korean / English) macOS installer,
# build/DS-785W-<version>.pkg.
#
# Compiles universal (arm64 + x86_64) binaries so one installer works on both
# Apple Silicon and Intel Macs (macOS 13+).
#
#   ./packaging/build-pkg.sh [version]
#
set -euo pipefail

VERSION="${1:-1.0.0}"
IDENTIFIER="com.hwisu.ds-785w"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BUILD="$HERE/build"

# Stage payloads on /tmp so ownership works cleanly even when the repo sits on
# an external volume mounted with noowners.
export TMPDIR=/tmp
STAGE="$(mktemp -d "/tmp/ds785w-pkg.XXXXXX")"
APP_PAYLOAD="$STAGE/app-payload"
CLI_PAYLOAD="$STAGE/cli-payload"
trap 'rm -rf "$STAGE"' EXIT

export COPYFILE_DISABLE=1

echo "Building DS-785W Studio & ds785w CLI $VERSION (universal arm64 + x86_64)"

mkdir -p "$BUILD"
mkdir -p "$APP_PAYLOAD/Applications" \
         "$CLI_PAYLOAD/usr/local/bin"

# --- 1. Build universal app bundle and CLI ---------------------------------
UNIVERSAL=1 VERSION="$VERSION" "$HERE/Scripts/build_app.sh"

# --- 2. Stage payloads cleanly (strip AppleDouble / quarantine xattrs) -----
echo "  staging payloads"
ditto --norsrc --noextattr --noacl \
    "$HERE/Dist/DS-785W Studio.app" \
    "$APP_PAYLOAD/Applications/DS-785W Studio.app"

ditto --norsrc --noextattr --noacl \
    "$HERE/Dist/bin/ds785w" \
    "$CLI_PAYLOAD/usr/local/bin/ds785w"

chmod 0755 "$CLI_PAYLOAD/usr/local/bin/ds785w"

/usr/bin/xattr -rc "$APP_PAYLOAD" "$CLI_PAYLOAD" 2>/dev/null || true
find "$APP_PAYLOAD" "$CLI_PAYLOAD" -name '._*' -delete 2>/dev/null || true

# Re-apply clean ad-hoc signature on staged copies after stripping xattrs
codesign --force --deep --sign - "$APP_PAYLOAD/Applications/DS-785W Studio.app" >/dev/null
codesign --force --sign - "$CLI_PAYLOAD/usr/local/bin/ds785w" >/dev/null

# --- 3. Build component packages -------------------------------------------
# Prevent macOS Installer from relocating the .app to an existing build copy
# (e.g. Dist/DS-785W Studio.app) instead of installing to /Applications.
echo "  pkgbuild (app + cli)"
pkgbuild --analyze --root "$APP_PAYLOAD" "$STAGE/app-component.plist" >/dev/null
if /usr/libexec/PlistBuddy -c "Print :0:BundleIsRelocatable" "$STAGE/app-component.plist" >/dev/null 2>&1; then
  /usr/libexec/PlistBuddy -c "Set :0:BundleIsRelocatable false" "$STAGE/app-component.plist"
fi

pkgbuild --root "$APP_PAYLOAD" \
         --component-plist "$STAGE/app-component.plist" \
         --scripts "$HERE/packaging/scripts" \
         --identifier "$IDENTIFIER.app" \
         --version "$VERSION" \
         --install-location / \
         --ownership recommended \
         "$STAGE/app.pkg" >/dev/null

pkgbuild --root "$CLI_PAYLOAD" \
         --identifier "$IDENTIFIER.cli" \
         --version "$VERSION" \
         --install-location / \
         --ownership recommended \
         "$STAGE/cli.pkg" >/dev/null

# --- 4. Assemble bilingual product archive ---------------------------------
sed "s/VERSION/$VERSION/g" "$HERE/packaging/distribution.xml" > "$STAGE/distribution.xml"

echo "  productbuild"
productbuild --distribution "$STAGE/distribution.xml" \
             --resources "$HERE/packaging/resources" \
             --package-path "$STAGE" \
             "$BUILD/DS-785W-$VERSION.pkg" >/dev/null

echo
echo "Built $BUILD/DS-785W-$VERSION.pkg ($(du -sh "$BUILD/DS-785W-$VERSION.pkg" | cut -f1))"
echo
echo "The package is unsigned (that requires a paid Developer ID Installer"
echo "certificate), so Gatekeeper may prompt on double-click. Either:"
echo "  right-click the .pkg > Open,  or"
echo "  sudo installer -pkg \"$BUILD/DS-785W-$VERSION.pkg\" -target /"
