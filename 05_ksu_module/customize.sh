#!/system/bin/sh
# vTEE Host universal ARM64 installer (KernelSU / KernelSU Next / Magisk / APatch)
SKIPUNZIP=0

type ui_print >/dev/null 2>&1 || ui_print() { echo "$*"; }
type abort >/dev/null 2>&1 || abort() { echo "ERROR: $*"; exit 1; }

_arch="${ARCH:-$(uname -m)}"
case "$_arch" in
    arm64|aarch64) ;;
    *) abort "Unsupported architecture: $_arch (requires arm64/aarch64)" ;;
esac

ui_print "- Installing vTEE Host (Host-OS AF_UNIX Virtual TEE)"

chmod 0755 "$MODPATH/bin/"* "$MODPATH/"*.sh 2>/dev/null || true
chmod 0644 "$MODPATH/lib64/"*.so* "$MODPATH/shim/"*.so 2>/dev/null || true

PATCHER="$MODPATH/bin/vtee_elfpatch"
SHIM_SRC="$MODPATH/shim/libvtee_hal_shim.so"
[ -x "$PATCHER" ] || abort "vtee_elfpatch missing or not executable"
[ -r "$SHIM_SRC" ] || abort "libvtee_hal_shim.so missing"

if [ "$KSU_METAMODULE" = "meta-nomount" ]; then
    VENDOR_OUT="$MODPATH/vendor/lib64"
    ODM_OUT="$MODPATH/odm/lib64"
else
    VENDOR_OUT="$MODPATH/system/vendor/lib64"
    ODM_OUT="$MODPATH/system/odm/lib64"
fi
mkdir -p "$VENDOR_OUT"

# 1. Discover exact KeyMint / RKP / Soter NDK libraries loaded by live HALs
TARGETS=""
LIVE_DOMAINS=""

for _p in /proc/[0-9]*; do
    [ -r "$_p/cmdline" ] || continue
    _cmd=$(tr '\0' ' ' < "$_p/cmdline" 2>/dev/null)
    case "$_cmd" in
        *keymint*|*strongbox*|*soter*)
            if [ -r "$_p/attr/current" ]; then
                _ctx=$(tr -d '\0\r\n' < "$_p/attr/current" 2>/dev/null)
                # Extract SELinux type (3rd colon-separated field: u:r:<type>:s0)
                _dom=$(printf '%s' "$_ctx" | cut -d: -f3)
                [ -n "$_dom" ] && LIVE_DOMAINS="$LIVE_DOMAINS $_dom"
            fi
            if [ -r "$_p/maps" ]; then
                _libs=$(grep -oE '/(vendor|odm)/lib64/(android\.hardware\.security\.(keymint|rkp)-V[0-9]+-ndk|vendor\.qti\.hardware\.soter-V[0-9]+-ndk)\.so' "$_p/maps" 2>/dev/null | sort -u)
                for _l in $_libs; do
                    case " $TARGETS " in
                        *" $_l "*) ;;
                        *) TARGETS="$TARGETS $_l" ;;
                    esac
                done
            fi ;;
    esac
done

# Fallback: scan /vendor/lib64 if live HAL maps did not yield KeyMint NDK libs
_has_km=0
for _t in $TARGETS; do
    case "$_t" in *keymint-V*-ndk.so) _has_km=1 ;; esac
done
if [ "$_has_km" -eq 0 ]; then
    for _l in /vendor/lib64/android.hardware.security.keymint-V*-ndk.so \
              /vendor/lib64/android.hardware.security.rkp-V*-ndk.so \
              /vendor/lib64/vendor.qti.hardware.soter-V*-ndk.so; do
        [ -r "$_l" ] || continue
        case " $TARGETS " in
            *" $_l "*) ;;
            *) TARGETS="$TARGETS $_l" ;;
        esac
    done
fi

[ -n "$TARGETS" ] || abort "No KeyMint AIDL NDK library found under /vendor/lib64 (requires Android 12+ KeyMint HAL)"

# 2. Patch each target library dynamically against THIS device's stock ELF
PATCHED_KM=0
PATCHED_TOTAL=0
NEED_ODM_SHIM=0

for _src in $TARGETS; do
    [ -r "$_src" ] || continue
    _base="${_src##*/}"
    case "$_src" in
        /odm/lib64/*)
            mkdir -p "$ODM_OUT"
            _dst="$ODM_OUT/$_base"
            NEED_ODM_SHIM=1 ;;
        *)
            _dst="$VENDOR_OUT/$_base" ;;
    esac

    _out=$("$PATCHER" "$_src" "$_dst" 2>&1)
    _rc=$?
    if [ "$_rc" -eq 0 ]; then
        ui_print "  [OK] $_base"
        PATCHED_TOTAL=$((PATCHED_TOTAL + 1))
        case "$_base" in *keymint-V*-ndk.so) PATCHED_KM=$((PATCHED_KM + 1)) ;; esac
    elif [ "$_rc" -eq 3 ]; then
        abort "Target $_src is already patched (another vTEE module is active). Disable/remove it, reboot, and install vtee_host again."
    else
        ui_print "  [SKIP] $_base ($_out)"
    fi
done

[ "$PATCHED_KM" -ge 1 ] || abort "Failed to patch any android.hardware.security.keymint-V*-ndk.so on this device"

cp -f "$SHIM_SRC" "$VENDOR_OUT/libvtee_hal_shim.so"
if [ "$NEED_ODM_SHIM" -eq 1 ]; then
    cp -f "$SHIM_SRC" "$ODM_OUT/libvtee_hal_shim.so"
fi

# 3. Append any newly discovered OEM HAL SELinux domains to sepolicy.rule
_added_doms=""
for _dom in $LIVE_DOMAINS; do
    case "$_dom" in
        ''|hal_keymint_server|hal_keymaster_server|vendor_hal_keymint_qti|vendor_hal_keymint_strongbox|vendor_hal_soter_qti)
            continue ;;
    esac
    case " $_added_doms " in
        *" $_dom "*) continue ;;
    esac
    _added_doms="$_added_doms $_dom"
    cat >> "$MODPATH/sepolicy.rule" <<EOF
allow $_dom $_dom unix_stream_socket { create connect read write sendto recvfrom getopt setopt getattr shutdown }
allow $_dom ksu unix_stream_socket connectto
allow $_dom su unix_stream_socket connectto
allow $_dom magisk unix_stream_socket connectto
allow $_dom init unix_stream_socket connectto
EOF
    ui_print "  [SEPOLICY] added detected HAL domain: $_dom"
done

# 4. Permissions and SELinux labels
chmod 0755 "$MODPATH/bin" "$MODPATH/lib64" "$VENDOR_OUT" 2>/dev/null || true
chmod 0644 "$VENDOR_OUT/"*.so 2>/dev/null || true
if command -v chcon >/dev/null 2>&1; then
    chcon u:object_r:vendor_file:s0 "$VENDOR_OUT/"*.so 2>/dev/null || true
    [ "$NEED_ODM_SHIM" -eq 1 ] && chcon u:object_r:vendor_file:s0 "$ODM_OUT/"*.so 2>/dev/null || true
fi

if [ -r /vendor/lib64/libkeymasterdeviceutils.so ]; then
    ui_print "- Qualcomm QTEE detected: onboard RKP self-signer (vtee_rkpsign) enabled"
else
    ui_print "- Non-Qualcomm platform: onboard QTEE RKP signer unavailable; place keybox.xml in /data/adb/tricky_store/"
fi

ui_print "- Patched $PATCHED_TOTAL HAL library(s). Reboot to activate vTEE Host."
