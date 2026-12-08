#!/bin/bash
# Verify a PUBLISHED zip against the PRIVATE master folder it was built from.
# Usage: ./verify-archive.sh <source-dir> [zip-path]
#        (zip defaults to ${SS_LIBRARY_DIR}/<basename of source-dir>.zip)
#
# Three checks, cheapest first:
#   1. entry count + every entry's size vs the master   (metadata only, seconds)
#   2. CRC32 of a sample of entries recomputed from the master   (minutes)
#   3. testzip() — every stored CRC in the archive re-checked    (reads the zip)
set -uo pipefail
cd "$(dirname "$(readlink -f "$0")")"
set -a; . ./.env; set +a
SRC="$(readlink -f "${1:?usage: $0 <source-dir> [zip-path]}")"
ZIP="${2:-${SS_LIBRARY_DIR:?}/$(basename "$SRC").zip}"

python3 - "$SRC" "$ZIP" <<'PY'
import os, sys, zipfile, zlib, random, time

src, zp = sys.argv[1], sys.argv[2]
top = os.path.basename(src)
fail = []

master = {}
for dp, dn, fn in os.walk(src):
    for f in fn:
        full = os.path.join(dp, f)
        master[os.path.join(top, os.path.relpath(full, src))] = full

z = zipfile.ZipFile(zp)
info = {i.filename: i for i in z.infolist() if not i.is_dir()}

print(f"master : {len(master)} files")
print(f"archive: {len(info)} entries")
print(f"zip64  : {os.path.getsize(zp) > 0xFFFFFFFF or len(z.infolist()) > 0xFFFF}")

missing = set(master) - set(info)
extra   = set(info) - set(master)
if missing: fail.append(f"{len(missing)} file(s) missing from archive, e.g. {list(missing)[:3]}")
if extra:   fail.append(f"{len(extra)} unexpected entr(ies), e.g. {list(extra)[:3]}")

bad_size = [k for k in (set(master) & set(info)) if info[k].file_size != os.path.getsize(master[k])]
if bad_size: fail.append(f"{len(bad_size)} size mismatch(es), e.g. {bad_size[:3]}")
print(f"CHECK 1 size/count: {'FAIL' if (missing or extra or bad_size) else 'PASS'}")

# --- CHECK 2: recompute CRC32 from the master for a sample, incl. the largest ---
shared = sorted(set(master) & set(info))
if shared:
    largest = max(shared, key=lambda k: info[k].file_size)
    sample = [largest] + random.sample([k for k in shared if k != largest],
                                       min(4, max(0, len(shared) - 1)))
    bad_crc = []
    for k in sample:
        c = 0
        with open(master[k], 'rb') as fh:
            while True:
                b = fh.read(8 << 20)
                if not b: break
                c = zlib.crc32(b, c)
        if (c & 0xFFFFFFFF) != info[k].CRC:
            bad_crc.append(k)
        print(f"  sample {os.path.basename(k):<28} {info[k].file_size/1e9:6.2f} GB  "
              f"{'OK' if k not in bad_crc else 'MISMATCH'}")
    if bad_crc: fail.append(f"CRC mismatch vs master: {bad_crc}")
    print(f"CHECK 2 sample CRC vs master: {'FAIL' if bad_crc else 'PASS'}")

# --- CHECK 3: every stored CRC in the archive ---
print("CHECK 3 testzip (reads the whole archive)...", flush=True)
t0 = time.time()
bad = z.testzip()
if bad: fail.append(f"testzip reported corrupt entry: {bad}")
print(f"CHECK 3 testzip: {'FAIL ('+str(bad)+')' if bad else 'PASS'}  [{(time.time()-t0)/60:.1f} min]")

print()
if fail:
    print("*** VERIFY FAILED ***")
    for f in fail: print("  -", f)
    sys.exit(1)
print("*** VERIFY CLEAN — archive matches the master, all CRCs good ***")
PY
