#!/usr/bin/env bash
set -euo pipefail

export PREFIX="${PREFIX:-$HOME/usr}"
export TMPDIR="$PREFIX/tmp"
export PATH="$PREFIX/bin:$HOME/runtime/bin:$HOME/.local/bin:$PATH"
mkdir -p "$TMPDIR"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DIST_MOD="$ROOT/dist/module"
OUT_ZIP="${1:-$ROOT/dist/vtee_host_v1.0_arm64_module.zip}"

echo "=== [1/4] Building Host-OS vTEE daemon, tools, ELF patcher, and HAL shim ==="
bash "$ROOT/01_host_vtee/build.sh"

echo "=== [2/4] Building optional Qualcomm RKP self-signer (vtee_rkpsign + kmcli) ==="
bash "$ROOT/03_rkp_signer/build_rkpsign.sh"

echo "=== [3/4] Building React + Tailwind WebUI ==="
if command -v npm >/dev/null 2>&1; then
  (
    cd "$ROOT/04_webui_src"
    if [ ! -d node_modules ] && [ -d "$HOME/.gemini/antigravity-app/scratch/gunyah-vtee-webui/node_modules" ]; then
      ln -s "$HOME/.gemini/antigravity-app/scratch/gunyah-vtee-webui/node_modules" node_modules
    fi
    if [ ! -d node_modules ]; then
      npm ci
    fi
    npm run build
  )
  rm -rf "$ROOT/05_ksu_module/webroot"
  mkdir -p "$ROOT/05_ksu_module/webroot"
  cp -a "$ROOT/04_webui_src/dist/." "$ROOT/05_ksu_module/webroot/"
else
  echo "WARN: npm not found, keeping prebuilt 05_ksu_module/webroot"
fi

echo "=== [4/4] Staging universal ARM64 KSU/Magisk/APatch module zip ==="
rm -rf "$DIST_MOD"
mkdir -p "$DIST_MOD/bin" "$DIST_MOD/lib64" "$DIST_MOD/shim"

cp -a "$ROOT/05_ksu_module/META-INF" "$DIST_MOD/"
cp "$ROOT/05_ksu_module/module.prop" "$DIST_MOD/"
cp "$ROOT/05_ksu_module/customize.sh" "$DIST_MOD/"
cp "$ROOT/05_ksu_module/sepolicy.rule" "$DIST_MOD/"
cp "$ROOT/05_ksu_module/post-fs-data.sh" "$DIST_MOD/"
cp "$ROOT/05_ksu_module/post-mount.sh" "$DIST_MOD/"
cp "$ROOT/05_ksu_module/service.sh" "$DIST_MOD/"
cp "$ROOT/05_ksu_module/boot-completed.sh" "$DIST_MOD/"
cp "$ROOT/05_ksu_module/uninstall.sh" "$DIST_MOD/"
cp -a "$ROOT/05_ksu_module/webroot" "$DIST_MOD/"

cp "$ROOT/01_host_vtee/build/vtee_hostd" "$DIST_MOD/bin/"
cp "$ROOT/01_host_vtee/build/vtee_client" "$DIST_MOD/bin/"
cp "$ROOT/01_host_vtee/build/vtee_provision" "$DIST_MOD/bin/"
cp "$ROOT/01_host_vtee/build/vtee_kbinfo" "$DIST_MOD/bin/"
cp "$ROOT/01_host_vtee/build/vtee_elfpatch" "$DIST_MOD/bin/"
cp "$ROOT/03_rkp_signer/build/vtee_rkpsign" "$DIST_MOD/bin/"
cp "$ROOT/03_rkp_signer/build/kmcli" "$DIST_MOD/bin/"
cp "$ROOT/03_rkp_signer/vtee_ctl.sh" "$DIST_MOD/bin/"
cp "$ROOT/03_rkp_signer/vtee_autorenew_daemon.sh" "$DIST_MOD/bin/"

cp "$ROOT/01_host_vtee/build/libvtee_hal_shim.so" "$DIST_MOD/shim/libvtee_hal_shim.so"
cp "$PREFIX/lib/libcrypto.so.3" "$DIST_MOD/lib64/libcrypto.so.3"

chmod 0755 "$DIST_MOD/bin/"* "$DIST_MOD/"*.sh
chmod 0644 "$DIST_MOD/module.prop" "$DIST_MOD/sepolicy.rule" \
           "$DIST_MOD/lib64/libcrypto.so.3" "$DIST_MOD/shim/libvtee_hal_shim.so"

mkdir -p "$(dirname "$OUT_ZIP")"
rm -f "$OUT_ZIP"
(cd "$DIST_MOD" && zip -qr9 "$OUT_ZIP" .)
ls -lh "$OUT_ZIP"
echo "=== DONE: $OUT_ZIP ==="
