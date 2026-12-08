#!/bin/bash
# Build a single-file download: <OUT>.zip in the PUBLIC library folder.
# Usage: ./make-archive.sh <source-dir> [out-name]
#
# The source is a PRIVATE master folder that is never mounted into any container;
# only the finished zip lands in ${SS_LIBRARY_DIR}. Put the two on different disks
# if you can, so the copy is not reading and writing the same spindle.
#
# Stored, not deflated: aimed at already-compressed media (video), where deflate
# costs hours of CPU and saves nothing.
#
# Builds as a DOTFILE and renames only on success. nginx autoindex skips
# dotfiles, so a visitor never sees — or downloads — a half-written archive.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"
set -a; . ./.env; set +a
SRC="$(readlink -f "${1:?usage: $0 <source-dir> [out-name]}")"
OUT="${2:-$(basename "$SRC")}"  # output basename; lets a folder with spaces/parens
                                # publish under a clean, URL-friendly name.
DST="${SS_LIBRARY_DIR:?}/$OUT.zip"
mkdir -p logs
LOG="$PWD/logs/make-archive-$OUT.log"

[ -d "$SRC" ] || { echo "no such master: $SRC" >&2; exit 1; }

{
echo "=== $(date -Is) building $DST from $SRC ==="
python3 - "$SRC" "$DST" <<'PY'
import os, sys, time, zipfile
src, dst = sys.argv[1], sys.argv[2]
part = os.path.join(os.path.dirname(dst), "." + os.path.basename(dst) + ".part")
top = os.path.basename(src)

files = []
for dp, dn, fn in os.walk(src):
    dn.sort()
    for f in sorted(fn):
        full = os.path.join(dp, f)
        files.append((full, os.path.join(top, os.path.relpath(full, src))))
total = sum(os.path.getsize(f) for f, _ in files)
print(f"{len(files)} files, {total/1e9:.2f} GB", flush=True)

done = 0
t0 = last = time.time()
with zipfile.ZipFile(part, "w", zipfile.ZIP_STORED, allowZip64=True) as z:
    for full, arc in files:
        z.write(full, arc)
        done += os.path.getsize(full)
        now = time.time()
        if now - last > 30:
            pct = 100 * done / total
            rate = done / (now - t0) / 1e6
            eta = (total - done) / (done / (now - t0)) if done else 0
            print(f"  {pct:5.1f}%  {done/1e9:6.2f}/{total/1e9:.2f} GB  {rate:6.1f} MB/s  eta {eta/60:.0f}m", flush=True)
            last = now

os.rename(part, dst)
print(f"done in {(time.time()-t0)/60:.1f} min -> {os.path.getsize(dst)/1e9:.2f} GB", flush=True)
PY
echo "=== $(date -Is) exit=$? ==="
} >> "$LOG" 2>&1
