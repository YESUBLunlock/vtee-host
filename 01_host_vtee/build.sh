#!/usr/bin/env bash
set -euo pipefail

export PREFIX="${PREFIX:-$HOME/usr}"
export TMPDIR="$PREFIX/tmp"
export PATH="$PREFIX/bin:$HOME/runtime/bin:$HOME/.local/bin:$PATH"
mkdir -p "$TMPDIR"

PROJ_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_DIR="$PROJ_DIR/build"
mkdir -p "$BUILD_DIR"

# Explicitly link OpenSSL 3 (libcrypto.so.3 depends only on libc.so + libdl.so)
OSSL_INC="$PREFIX/include/openssl-3"
OSSL_LIB="$PREFIX/lib/libcrypto.so.3"
if [ ! -d "$OSSL_INC/openssl" ] || [ ! -f "$OSSL_LIB" ]; then
  OSSL_INC="$PREFIX/include"
  OSSL_LIB="-L$PREFIX/lib -lcrypto"
fi

echo "[1/6] Compiling vtee_hostd (Host-OS AF_UNIX Virtual TEE daemon)..."
clang -O2 -march=armv8-a -Wall -Wextra \
  -I"$OSSL_INC" -I"$PREFIX/include" \
  -Wl,-rpath,'$ORIGIN/../lib64' -Wl,-rpath,"$PREFIX/lib" \
  "$PROJ_DIR/vtee_hostd.c" $OSSL_LIB \
  -o "$BUILD_DIR/vtee_hostd"

echo "[2/6] Compiling vtee_client (Host-OS verifier & controller)..."
clang -O2 -march=armv8-a -Wall -Wextra \
  -I"$OSSL_INC" -I"$PREFIX/include" \
  -Wl,-rpath,'$ORIGIN/../lib64' -Wl,-rpath,"$PREFIX/lib" \
  "$PROJ_DIR/vtee_client.c" $OSSL_LIB \
  -o "$BUILD_DIR/vtee_client"

echo "[3/6] Compiling vtee_provision (keybox / RoT / policy provisioner)..."
clang -O2 -march=armv8-a -Wall -Wextra \
  -I"$OSSL_INC" -I"$PREFIX/include" \
  -Wl,-rpath,'$ORIGIN/../lib64' -Wl,-rpath,"$PREFIX/lib" \
  "$PROJ_DIR/vtee_provision.c" $OSSL_LIB \
  -o "$BUILD_DIR/vtee_provision"

echo "[4/6] Compiling vtee_kbinfo (keybox & RKP metadata inspector)..."
clang -O2 -march=armv8-a -Wall -Wextra \
  -I"$OSSL_INC" -I"$PREFIX/include" \
  -Wl,-rpath,'$ORIGIN/../lib64' -Wl,-rpath,"$PREFIX/lib" \
  "$PROJ_DIR/vtee_kbinfo.c" $OSSL_LIB \
  -o "$BUILD_DIR/vtee_kbinfo"

echo "[5/6] Compiling vtee_elfpatch (zero-dep pure-C ARM64 ELF64 patcher)..."
clang -O2 -march=armv8-a -Wall -Wextra -Werror \
  "$PROJ_DIR/vtee_elfpatch.c" \
  -o "$BUILD_DIR/vtee_elfpatch"

echo "[6/6] Compiling libvtee_hal_shim.so (zero-libcrypto KeyMint/RKP/Soter HAL interposer)..."
clang --target=aarch64-linux-android31 -shared -fPIC -O2 -march=armv8-a -mbranch-protection=standard -Wall -Wextra \
  -I"$PREFIX/include" \
  -Wl,-soname,libvtee_hal_shim.so \
  "$PROJ_DIR/libvtee_hal_shim.c" \
  /system/lib64/libbinder_ndk.so /system/lib64/liblog.so \
  -o "$BUILD_DIR/libvtee_hal_shim.so"

echo "[*] Scrubbing build-host RUNPATHs for universal device portability..."
python3 - "$BUILD_DIR" <<'PY'
import os, struct, sys

DT_NULL = 0
DT_RUNPATH = 29
DT_RPATH = 15

def scrub(path, new_rpath):
    data = bytearray(open(path, "rb").read())
    e_shoff = struct.unpack_from("<Q", data, 40)[0]
    e_shentsize, e_shnum, e_shstrndx = struct.unpack_from("<HHH", data, 58)
    shstr_off = struct.unpack_from("<Q", data, e_shoff + e_shstrndx * e_shentsize + 24)[0]
    secs = {}
    for i in range(e_shnum):
        off = e_shoff + i * e_shentsize
        sh_name, _, _, _, sh_offset, sh_size = struct.unpack_from("<IIQQQQ", data, off)
        name = bytes(data[shstr_off + sh_name :]).split(b"\x00", 1)[0].decode()
        secs[name] = (sh_offset, sh_size)
    dyn_off, dyn_sz = secs[".dynamic"]
    str_off, str_sz = secs[".dynstr"]
    entries = []
    for o in range(dyn_off, dyn_off + dyn_sz, 16):
        tag, val = struct.unpack_from("<qQ", data, o)
        entries.append((tag, val))
        if tag == DT_NULL:
            break
    out_entries = []
    for tag, val in entries:
        if tag in (DT_RUNPATH, DT_RPATH):
            s0 = str_off + val
            s1 = data.index(0, s0)
            old_len = s1 - s0
            if new_rpath is None:
                data[s0:s1] = b"\x00" * old_len
                continue
            nb = new_rpath.encode()
            if len(nb) > old_len:
                raise RuntimeError(f"new_rpath too long for {path}")
            data[s0:s1] = nb + b"\x00" * (old_len - len(nb))
            out_entries.append((DT_RUNPATH, val))
        else:
            out_entries.append((tag, val))
    while len(out_entries) < len(entries):
        out_entries.append((DT_NULL, 0))
    for i, (tag, val) in enumerate(out_entries):
        struct.pack_into("<qQ", data, dyn_off + i * 16, tag, val)
    open(path, "wb").write(data)

bdir = sys.argv[1]
for b in ("vtee_hostd", "vtee_client", "vtee_provision", "vtee_kbinfo"):
    scrub(os.path.join(bdir, b), "$ORIGIN/../lib64")
for b in ("vtee_elfpatch", "libvtee_hal_shim.so"):
    scrub(os.path.join(bdir, b), None)
PY

echo "=== Dependency audit (DT_NEEDED) ==="
for b in vtee_hostd vtee_client vtee_provision vtee_kbinfo vtee_elfpatch libvtee_hal_shim.so; do
  echo "--- $b ---"
  readelf -d "$BUILD_DIR/$b" | grep -E "NEEDED|SONAME|RUNPATH|RPATH" || true
done
ls -lh "$BUILD_DIR/"
