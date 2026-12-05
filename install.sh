#!/bin/bash
#
# Build and install DS-785W Studio.app (/Applications) and ds785w (/usr/local/bin).
#
#   sudo ./install.sh [--no-cli] [--universal]
#
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
INSTALL_CLI=1
UNIVERSAL_FLAG=0

while [ $# -gt 0 ]; do
  case "$1" in
    --no-cli)    INSTALL_CLI=0; shift ;;
    --universal) UNIVERSAL_FLAG=1; shift ;;
    -h|--help)   sed -n '2,6p' "$0"; exit 0 ;;
    *)           echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

if [ "$(id -u)" -ne 0 ]; then
  echo "This installer needs root to write to /Applications and /usr/local/bin." >&2
  echo "Re-run as: sudo $0 $*" >&2
  exit 1
fi

if [ ! -d "$HERE/Dist/DS-785W Studio.app" ] || [ "$UNIVERSAL_FLAG" -eq 1 ]; then
  UNIVERSAL="$UNIVERSAL_FLAG" "$HERE/Scripts/build_app.sh"
fi

pkill -x DS785WStudio >/dev/null 2>&1 || true

rm -rf "/Applications/DS-785W Studio.app"
ditto "$HERE/Dist/DS-785W Studio.app" "/Applications/DS-785W Studio.app"
xattr -dr com.apple.quarantine "/Applications/DS-785W Studio.app" >/dev/null 2>&1 || true

LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
if [ -x "$LSREGISTER" ]; then
  "$LSREGISTER" -f "/Applications/DS-785W Studio.app" >/dev/null 2>&1 || true
fi
mdimport "/Applications/DS-785W Studio.app" >/dev/null 2>&1 || true
echo "  App -> /Applications/DS-785W Studio.app"

if [ "$INSTALL_CLI" -eq 1 ]; then
  install -d -o root -g wheel -m 0755 /usr/local/bin
  install -o root -g wheel -m 0755 "$HERE/Dist/bin/ds785w" /usr/local/bin/ds785w
  echo "  CLI -> /usr/local/bin/ds785w"
fi

echo
echo "Done. Launch 'DS-785W Studio' from /Applications or run 'ds785w --help'."
