#!/bin/bash
# Publish a SHA-256 next to an archive in the public library so a recipient can
# prove a very large download arrived intact.
#
# Usage: ./checksum-archive.sh <name>      (checks ${SS_LIBRARY_DIR}/<name>.zip)
#
# Staged as a DOTFILE in the same folder: nginx refuses to list or serve
# dotfiles, so an in-progress checksum is never visible. Same filesystem, so the
# final rename is atomic.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"
set -a; . ./.env; set +a
NAME="${1:?usage: $0 <archive-name-without-.zip>}"
cd "${SS_LIBRARY_DIR:?}"
[ -f "$NAME.zip" ] || { echo "no such archive: $NAME.zip" >&2; exit 1; }
sha256sum "$NAME.zip" > ".$NAME.zip.sha256.tmp"
mv ".$NAME.zip.sha256.tmp" "$NAME.zip.sha256"
echo "published:"; cat "$NAME.zip.sha256"
