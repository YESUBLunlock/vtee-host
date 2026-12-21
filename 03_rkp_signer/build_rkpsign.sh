#!/usr/bin/env bash
set -euo pipefail

export PREFIX="${PREFIX:-$HOME/usr}"
export TMPDIR="$PREFIX/tmp"
export PATH="$PREFIX/bin:$HOME/runtime/bin:$HOME/.local/bin:$PATH"
mkdir -p "$TMPDIR"

DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD="$DIR/build"
mkdir -p "$BUILD"

echo "[1/3] Compiling vtee_rkpsign (libc + libdl only)..."
aarch64-linux-android-clang -O2 -march=armv8-a -Wall -Wextra -Werror \
  "$DIR/vtee_rkpsign.c" -ldl -o "$BUILD/vtee_rkpsign"

echo "[2/3] Compiling kmcli (libc + libdl only)..."
aarch64-linux-android-clang -O2 -march=armv8-a -Wall -Wextra -Werror \
  "$DIR/kmcli.c" -ldl -o "$BUILD/kmcli"

python3 - "$BUILD" <<'PY'
import os, struct, sys
DT_NULL, DT_RUNPATH, DT_RPATH = 0, 29, 15
for b in ("vtee_rkpsign", "kmcli"):
    p = os.path.join(sys.argv[1], b)
    data = bytearray(open(p, "rb").read())
    e_shoff = struct.unpack_from("<Q", data, 40)[0]
    e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", data, 58)
    shstr_off = struct.unpack_from("<Q", data, e_shoff + e_shstrndx * e_shentsize + 24)[0]
    secs = {}
    for i in range(e_shnum):
        off = e_shoff + i * e_shentsize
        sh_name, _, _, _, sh_offset, sh_size = struct.unpack_from("<IIQQQQ", data, off)
        secs[bytes(data[shstr_off + sh_name :]).split(b"\x00", 1)[0].decode()] = (sh_offset, sh_size)
    dyn_off, dyn_sz = secs[".dynamic"]
    str_off, _ = secs[".dynstr"]
    entries = []
    for o in range(dyn_off, dyn_off + dyn_sz, 16):
        tag, val = struct.unpack_from("<qQ", data, o)
        entries.append((tag, val))
        if tag == DT_NULL: break
    out = []
    for tag, val in entries:
        if tag in (DT_RUNPATH, DT_RPATH):
            s0 = str_off + val
            s1 = data.index(0, s0)
            data[s0:s1] = b"\x00" * (s1 - s0)
        else:
            out.append((tag, val))
    while len(out) < len(entries): out.append((DT_NULL, 0))
    for i, (tag, val) in enumerate(out):
        struct.pack_into("<qQ", data, dyn_off + i * 16, tag, val)
    open(p, "wb").write(data)
PY

echo "[3/3] Running offline selftest..."
"$BUILD/vtee_rkpsign" --selftest
ls -lh "$BUILD/vtee_rkpsign" "$BUILD/kmcli"
