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

# Install `ds785w` CLI into user/system PATH so terminal usage works immediately.
BUNDLED_CLI="${DEST_APP}/Contents/MacOS/ds785w"
if [[ -x "${BUNDLED_CLI}" ]]; then
  if [[ -w "/usr/local/bin" ]]; then
    ln -sf "${BUNDLED_CLI}" "/usr/local/bin/ds785w"
    echo "Linked CLI to /usr/local/bin/ds785w"
  fi
  if [[ -d "/opt/homebrew/bin" && -w "/opt/homebrew/bin" ]]; then
    ln -sf "${BUNDLED_CLI}" "/opt/homebrew/bin/ds785w"
    echo "Linked CLI to /opt/homebrew/bin/ds785w"
  fi
  mkdir -p "${HOME}/.local/bin"
  ln -sf "${BUNDLED_CLI}" "${HOME}/.local/bin/ds785w"
  echo "Linked CLI to ${HOME}/.local/bin/ds785w"
fi

echo "Installed to ${DEST_APP} and indexed for Spotlight."
