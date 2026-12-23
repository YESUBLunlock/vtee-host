#!/system/bin/sh
MODDIR="${0%/*}"
STATE_DIR="/data/adb/vtee_host"
BOOTLOG="$STATE_DIR/boot.log"
TS_DIR="/data/adb/tricky_store"
SOCK_NAME="km_ipc_svc"

mkdir -p "$STATE_DIR"
chmod 0700 "$STATE_DIR"

log_msg() {
    printf '%s [vtee_host] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$BOOTLOG"
}

discover_svcs() {
    getprop 2>/dev/null | sed -n 's/^\[init\.svc\.\([^]]*\)\]: \[running\]$/\1/p' | \
        grep -iE 'keymint|strongbox|soter' | sort -u
}

(
    exec </dev/null >>"$BOOTLOG" 2>&1
    chmod 0755 "$MODDIR/bin/vtee_hostd" "$MODDIR/bin/vtee_client" "$MODDIR/bin/vtee_provision" 2>/dev/null || true

    if ! "$MODDIR/bin/vtee_client" ping --sock "$SOCK_NAME" >/dev/null 2>&1; then
        rm -f "$STATE_DIR/daemon.log" "$STATE_DIR/daemon.pid"
        "$MODDIR/bin/vtee_hostd" \
            --sock "$SOCK_NAME" \
            --pidfile "$STATE_DIR/daemon.pid" \
            </dev/null >"$STATE_DIR/daemon.log" 2>&1 &
        _dpid=$!
        echo "$_dpid" > "$STATE_DIR/daemon.pid"
        log_msg "launched vtee_hostd pid=$_dpid sock=@$SOCK_NAME"
    else
        log_msg "vtee_hostd already answering ping"
    fi

    _ready=0
    _j=0
    while [ "$_j" -lt 60 ]; do
        if "$MODDIR/bin/vtee_client" ping --sock "$SOCK_NAME" >/dev/null 2>&1; then
            _ready=1
            break
        fi
        sleep 0.05
        _j=$((_j + 1))
    done

    if [ "$_ready" -ne 1 ]; then
        log_msg "ERROR: vtee_hostd did not answer AF_UNIX ping"
        exit 1
    fi

    _rel=$(getprop ro.build.version.release 2>/dev/null)
    _maj=${_rel%%.*}
    case "$_maj" in
        ''|*[!0-9]*) _osver=160000 ;;
        *) _osver=$((_maj * 10000)) ;;
    esac

    set -- --os-version "$_osver" --sock "$SOCK_NAME"
    if [ -s "$TS_DIR/keybox.xml" ]; then
        set -- "$@" --keybox "$TS_DIR/keybox.xml"
    elif [ -s "$STATE_DIR/keybox.xml" ]; then
        set -- "$@" --keybox "$STATE_DIR/keybox.xml"
    fi
    if [ ! -f "$STATE_DIR/hide_strongbox" ] && [ ! -f "$STATE_DIR/sb_passthrough" ]; then
        if [ -s "$TS_DIR/strongbox_keybox.xml" ]; then
            set -- "$@" --strongbox-keybox "$TS_DIR/strongbox_keybox.xml"
        elif [ -s "$STATE_DIR/strongbox_keybox.xml" ]; then
            set -- "$@" --strongbox-keybox "$STATE_DIR/strongbox_keybox.xml"
        fi
    fi
    [ -s "$STATE_DIR/allowlist.txt" ] && set -- "$@" --allowlist "$STATE_DIR/allowlist.txt"
    [ -s "$TS_DIR/boot_key.bin" ] && set -- "$@" --boot-key "$TS_DIR/boot_key.bin"
    if [ -s "$TS_DIR/boot_hash.bin" ]; then
        set -- "$@" --boot-hash "$TS_DIR/boot_hash.bin"
    else
        _vb=$(getprop ro.boot.vbmeta.digest 2>/dev/null)
        [ -n "$_vb" ] && set -- "$@" --boot-hash-hex "$_vb"
    fi
    [ -s "$TS_DIR/security_patch.txt" ] && set -- "$@" --patch "$TS_DIR/security_patch.txt"
    [ -f "$STATE_DIR/strongbox_subca" ] && set -- "$@" --strongbox-subca
    [ -f "$STATE_DIR/rkp_passthrough" ] && set -- "$@" --rkp-passthrough
    [ -f "$STATE_DIR/hide_strongbox" ] && set -- "$@" --hide-strongbox
    if [ -f "$STATE_DIR/sb_passthrough" ] && [ ! -f "$STATE_DIR/hide_strongbox" ]; then
        set -- "$@" --sb-passthrough
    fi

    "$MODDIR/bin/vtee_provision" "$@"
    "$MODDIR/bin/vtee_client" ping --sock "$SOCK_NAME"

    if [ "${VTEE_NO_HAL_RESTART:-0}" != "1" ]; then
        _bc=0
        _w=0
        while [ "$_w" -lt 90 ]; do
            if [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ]; then
                _bc=1
                break
            fi
            sleep 1
            _w=$((_w + 1))
        done

        if [ "$_bc" -eq 1 ] && { [ -r /vendor/lib64/libvtee_hal_shim.so ] || [ -r /odm/lib64/libvtee_hal_shim.so ]; } && \
           "$MODDIR/bin/vtee_client" ping --sock "$SOCK_NAME" >/dev/null 2>&1; then
            _unshimmed=0
            for _p in /proc/[0-9]*; do
                [ -r "$_p/cmdline" ] || continue
                _cmd=$(tr '\0' ' ' < "$_p/cmdline" 2>/dev/null)
                case "$_cmd" in
                    *keymint*|*strongbox*)
                        if ! grep -q 'libvtee_hal_shim.so' "$_p/maps" 2>/dev/null; then
                            _unshimmed=1
                        fi ;;
                esac
            done

            if [ "$_unshimmed" -eq 1 ]; then
                _svcs=$(discover_svcs)
                log_msg "fallback HAL handoff: restarting ${_svcs:-none}"
                for _svc in $_svcs; do
                    stop "$_svc" 2>/dev/null || true
                    start "$_svc" 2>/dev/null || true
                done
                sleep 1
                stop keystore2 2>/dev/null || true
                start keystore2 2>/dev/null || true
                sleep 1
            else
                log_msg "KeyMint HALs already shimmed pre-zygote; keeping keystore2 intact"
            fi

            for _p in /proc/[0-9]*; do
                [ -r "$_p/cmdline" ] || continue
                _cmd=$(tr '\0' ' ' < "$_p/cmdline" 2>/dev/null)
                case "$_cmd" in
                    *keymint*|*strongbox*|*soter*)
                        _c=$(grep -c 'libvtee_hal_shim.so' "$_p/maps" 2>/dev/null || echo 0)
                        log_msg "boot-state pid=${_p##*/} shim_maps=$_c cmd=$_cmd" ;;
                esac
            done
            log_msg "boot-state keystore2=$(pidof keystore2 2>/dev/null || echo none)"
        fi
    fi
) &

exit 0
