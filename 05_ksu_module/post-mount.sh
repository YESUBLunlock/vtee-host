#!/system/bin/sh
MODDIR="${0%/*}"
STATE_DIR="/data/adb/vtee_host"
BOOTLOG="$STATE_DIR/boot.log"

mkdir -p "$STATE_DIR"
chmod 0700 "$STATE_DIR"

log_msg() {
    printf '%s [vtee_host:post-mount] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$BOOTLOG"
}

[ -r /vendor/lib64/libvtee_hal_shim.so ] || [ -r /odm/lib64/libvtee_hal_shim.so ] || exit 0

# Discover running KeyMint / StrongBox / Soter init services dynamically
discover_svcs() {
    getprop 2>/dev/null | sed -n 's/^\[init\.svc\.\([^]]*\)\]: \[running\]$/\1/p' | \
        grep -iE 'keymint|strongbox|soter' | sort -u
}

need_km_restart=0
for _p in /proc/[0-9]*; do
    [ -r "$_p/cmdline" ] || continue
    _cmd=$(tr '\0' ' ' < "$_p/cmdline" 2>/dev/null)
    case "$_cmd" in
        *keymint*|*strongbox*)
            if ! grep -q 'libvtee_hal_shim.so' "$_p/maps" 2>/dev/null; then
                need_km_restart=1
                break
            fi ;;
    esac
done

if [ "$need_km_restart" -eq 1 ]; then
    _svcs=$(discover_svcs)
    log_msg "pre-zygote HAL handoff: restarting services: ${_svcs:-none}"
    for _svc in $_svcs; do
        stop "$_svc" 2>/dev/null || true
    done
    for _svc in $_svcs; do
        start "$_svc" 2>/dev/null || true
    done
    sleep 0.5
    stop keystore2 2>/dev/null || true
    start keystore2 2>/dev/null || true
    sleep 0.5
    log_msg "pre-zygote keystore2=$(pidof keystore2 2>/dev/null || echo none)"
fi

exit 0
