#!/bin/bash
#
# Copies this checkout's assembled SSH-ramdisk overlay (scripts/ssh-ramdisk-overlay: dropbear,
# host keys, the launch item, the pod-side programs) into the app's folder in Application
# Support. A notarized HomePod Hospital carries only the hpdiag-* scripts; it builds its SSH
# ramdisk from the overlay this puts in place. Run it once per Mac, and again when the overlay
# changes.
#
#   ./scripts/install-ssh-overlay.sh
set -euo pipefail
cd "$(dirname "$0")/.."
SRC="$PWD/scripts/ssh-ramdisk-overlay"
[ -e "$SRC/usr/local/bin/dropbear" ] || { echo "This checkout's overlay has no dropbear in it (scripts/ssh-ramdisk-overlay/usr/local/bin): nothing to install."; exit 1; }
BASE="$HOME/Library/Application Support"
# the same folder the app uses: "HomePod Hospital", or "HomePod Restore" on a Mac from before the rename
DIR="$BASE/HomePod Hospital"
if [ ! -d "$DIR" ] && [ -d "$BASE/HomePod Restore" ]; then DIR="$BASE/HomePod Restore"; fi
mkdir -p "$DIR"
# ditto, not cp: some overlay files have flags that make cp -a fail (the same reason build-ssh-ramdisk.sh uses it)
ditto "$SRC" "$DIR/ssh-ramdisk-overlay"
echo "Installed: $DIR/ssh-ramdisk-overlay ($(find "$DIR/ssh-ramdisk-overlay" -type f | wc -l | tr -d ' ') files)"
