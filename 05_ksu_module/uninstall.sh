#!/system/bin/sh
MODDIR="${0%/*}"
STATE_DIR="/data/adb/vtee_host"

if [ -x "$MODDIR/bin/vtee_client" ]; then
    "$MODDIR/bin/vtee_client" shutdown --sock km_ipc_svc >/dev/null 2>&1 || true
fi

if [ -f "$STATE_DIR/daemon.pid" ]; then
    _pid=$(cat "$STATE_DIR/daemon.pid" 2>/dev/null)
    if [ -n "$_pid" ] && kill -0 "$_pid" 2>/dev/null; then
        kill "$_pid" 2>/dev/null || true
        sleep 0.2
        kill -9 "$_pid" 2>/dev/null || true
    fi
fi

if [ -f "$STATE_DIR/auto_renew.pid" ]; then
    _apid=$(cat "$STATE_DIR/auto_renew.pid" 2>/dev/null)
    [ -n "$_apid" ] && kill "$_apid" 2>/dev/null || true
fi

rm -rf "$STATE_DIR"
exit 0
