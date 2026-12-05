#!/bin/bash
#
# Remove DS-785W Studio.app and /usr/local/bin/ds785w.
#
#   sudo ./uninstall.sh [--purge-config]
#
set -euo pipefail

PURGE_CONFIG=0
while [ $# -gt 0 ]; do
  case "$1" in
    --purge-config) PURGE_CONFIG=1; shift ;;
    -h|--help)      sed -n '2,6p' "$0"; exit 0 ;;
    *)              echo "Unknown option: $1" >&2; exit 2 ;;
  esac
done

if [ "$(id -u)" -ne 0 ]; then
  echo "Re-run as: sudo $0 $*" >&2
  exit 1
fi

pkill -x DS785WStudio >/dev/null 2>&1 || true

if [ -d "/Applications/DS-785W Studio.app" ]; then
  rm -rf "/Applications/DS-785W Studio.app"
  echo "  Removed /Applications/DS-785W Studio.app"
fi

if [ -f "/usr/local/bin/ds785w" ]; then
  rm -f "/usr/local/bin/ds785w"
  echo "  Removed /usr/local/bin/ds785w"
fi

pkgutil --forget com.hwisu.ds-785w.app >/dev/null 2>&1 || true
pkgutil --forget com.hwisu.ds-785w.cli >/dev/null 2>&1 || true

if [ "$PURGE_CONFIG" -eq 1 ]; then
  TARGET_USER="${SUDO_USER:-$USER}"
  USER_HOME="$(eval echo "~$TARGET_USER")"
  rm -rf "$USER_HOME/Library/Application Support/DS785WStudio"
  echo "  Removed $USER_HOME/Library/Application Support/DS785WStudio"
fi

echo "Done."
