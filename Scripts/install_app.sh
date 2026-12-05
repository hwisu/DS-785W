#!/bin/zsh
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SRC_APP="${ROOT_DIR}/Dist/DS-785W Studio.app"
DEST_APP="/Applications/DS-785W Studio.app"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

if [[ ! -d "${SRC_APP}" ]]; then
  "${ROOT_DIR}/Scripts/build_app.sh"
fi

pkill -x DS785WStudio || true
rm -rf "${DEST_APP}"
ditto "${SRC_APP}" "${DEST_APP}"
xattr -cr "${DEST_APP}" || true

if [[ -x "${LSREGISTER}" ]]; then
  "${LSREGISTER}" -f "${DEST_APP}" || true
fi
mdimport "${DEST_APP}" || true

echo "Installed to ${DEST_APP} and indexed for Spotlight."
