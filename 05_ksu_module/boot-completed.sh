#!/system/bin/sh
MOD="${0%/*}"
STATE="/data/adb/vtee_host"

if [ -r "$STATE/auto_renew.conf" ] && grep -q '^enabled=1$' "$STATE/auto_renew.conf" 2>/dev/null; then
    "$MOD/bin/vtee_autorenew_daemon.sh" boot >/dev/null 2>&1 </dev/null &
fi

exit 0
