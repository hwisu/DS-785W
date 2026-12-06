#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
UNIVERSAL="${UNIVERSAL:-0}"
VERSION="${VERSION:-1.3.0}"
BUILD_DIR="${BUILD_DIR:-/tmp/ds785w-release-build}"
DIST_DIR="${ROOT_DIR}/Dist"
APP_BUNDLE="${DIST_DIR}/DS-785W Studio.app"

mkdir -p /tmp/swift-module-cache /tmp/clang-module-cache
export TMPDIR=/tmp
export CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache

if [[ "${UNIVERSAL}" == "1" ]]; then
  echo "[1/3] Building ds785w CLI and DS785WStudio (release, universal arm64 + x86_64)..."
  swift build \
    --build-system native \
    --disable-sandbox \
    --package-path "${ROOT_DIR}" \
    --scratch-path "${BUILD_DIR}" \
    -c release \
    --arch arm64 \
    --arch x86_64 \
    -Xlinker -dead_strip \
    -Xswiftc -module-cache-path \
    -Xswiftc /tmp/swift-module-cache
  if [[ -x "${BUILD_DIR}/apple/Products/Release/DS785WStudio" ]]; then
    BIN_DIR="${BUILD_DIR}/apple/Products/Release"
  else
    BIN_DIR="${BUILD_DIR}/release"
  fi
else
  echo "[1/3] Building ds785w CLI and DS785WStudio (release)..."
  swift build \
    --build-system native \
    --disable-sandbox \
    --package-path "${ROOT_DIR}" \
    --scratch-path "${BUILD_DIR}" \
    -c release \
    -Xlinker -dead_strip \
    -Xswiftc -module-cache-path \
    -Xswiftc /tmp/swift-module-cache
  BIN_DIR="${BUILD_DIR}/release"
fi

echo "[2/3] Assembling macOS app bundle at ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS"
mkdir -p "${APP_BUNDLE}/Contents/Resources/ko.lproj"
mkdir -p "${APP_BUNDLE}/Contents/Resources/en.lproj"
rm -rf "${DIST_DIR}/DS785W Studio.app"

cp "${BIN_DIR}/DS785WStudio" "${APP_BUNDLE}/Contents/MacOS/DS785WStudio"
cp "${BIN_DIR}/ds785w" "${APP_BUNDLE}/Contents/MacOS/ds785w"
mkdir -p "${DIST_DIR}/bin"
cp "${BIN_DIR}/ds785w" "${DIST_DIR}/bin/ds785w"

# Keep full debug symbols OUTSIDE the bundle, then strip symbol tables from shipped binaries.
SYM_DIR="${DIST_DIR}/dSYM"
rm -rf "${SYM_DIR}"
mkdir -p "${SYM_DIR}"
if command -v dsymutil >/dev/null 2>&1; then
  dsymutil "${BIN_DIR}/DS785WStudio" -o "${SYM_DIR}/DS785WStudio.dSYM" 2>/dev/null || true
  dsymutil "${BIN_DIR}/ds785w" -o "${SYM_DIR}/ds785w.dSYM" 2>/dev/null || true
fi
strip -x "${APP_BUNDLE}/Contents/MacOS/DS785WStudio"
strip -x "${APP_BUNDLE}/Contents/MacOS/ds785w"
strip -x "${DIST_DIR}/bin/ds785w"

# Generate 100% original procedural vector AppIcon.icns (zero vendor assets copied or bundled)
ICONSET_DIR="${BUILD_DIR}/AppIcon.iconset"
rm -rf "${ICONSET_DIR}"
swift \
  -module-cache-path /tmp/swift-module-cache \
  "${ROOT_DIR}/Scripts/generate_icon.swift" "${ICONSET_DIR}" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
if [[ ! -s "${APP_BUNDLE}/Contents/Resources/AppIcon.icns" ]] && command -v iconutil >/dev/null 2>&1; then
  iconutil -c icns "${ICONSET_DIR}" -o "${APP_BUNDLE}/Contents/Resources/AppIcon.icns" || true
fi

cat > "${APP_BUNDLE}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>ko</string>
    <key>CFBundleDisplayName</key>
    <string>DS-785W Studio</string>
    <key>CFBundleExecutable</key>
    <string>DS785WStudio</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.hwisu.ds-785w.studio</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>DS-785W Studio</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>${VERSION}</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>CFBundleSpokenName</key>
    <string>DS785W Studio Document Scanner</string>
    <key>NSHumanReadableCopyright</key>
    <string>MIT License. Independent project, not affiliated with Seiko Epson Corporation.</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.utilities</string>
    <key>LSMinimumSystemVersion</key>
    <string>13.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSLocalNetworkUsageDescription</key>
    <string>Wi-Fi 네트워크에 연결된 Epson DS-785W 스캐너를 탐색하고 제어하기 위해 로컬 네트워크 권한이 필요합니다.</string>
    <key>NSBonjourServices</key>
    <array>
        <string>_scanner._tcp</string>
        <string>_uscan._tcp</string>
        <string>_uscans._tcp</string>
    </array>
    <key>NSAppleEventsUsageDescription</key>
    <string>USB 연결 시 백그라운드 스캐너 모니터의 포트 점유를 잠시 해제하고 스캔 후 복원하기 위해 사용합니다.</string>
</dict>
</plist>
PLIST

cat > "${APP_BUNDLE}/Contents/Resources/ko.lproj/InfoPlist.strings" <<'STRINGS'
"CFBundleDisplayName" = "DS-785W Studio";
"CFBundleName" = "DS-785W Studio";
STRINGS

cat > "${APP_BUNDLE}/Contents/Resources/en.lproj/InfoPlist.strings" <<'STRINGS'
"CFBundleDisplayName" = "DS-785W Studio";
"CFBundleName" = "DS-785W Studio";
STRINGS

echo "[3/3] Ad-hoc signing app bundle and CLI..."
codesign --force --sign - "${APP_BUNDLE}/Contents/MacOS/ds785w"
codesign --force --deep --sign - "${APP_BUNDLE}"
codesign --force --sign - "${DIST_DIR}/bin/ds785w"

echo "Build complete:"
echo "  App  : ${APP_BUNDLE} ($(du -sh "${APP_BUNDLE}" | cut -f1))"
echo "  CLI  : ${DIST_DIR}/bin/ds785w"
echo "  Arch : $(lipo -archs "${APP_BUNDLE}/Contents/MacOS/DS785WStudio" 2>/dev/null || uname -m)"
echo "  dSYM : ${SYM_DIR}"
