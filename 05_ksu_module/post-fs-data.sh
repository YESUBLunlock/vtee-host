#!/system/bin/sh
MODDIR="${0%/*}"

chmod 0755 "$MODDIR/bin" "$MODDIR/lib64" 2>/dev/null || true
chmod 0755 "$MODDIR/bin/vtee_hostd" "$MODDIR/bin/vtee_client" "$MODDIR/bin/vtee_provision" \
           "$MODDIR/bin/vtee_kbinfo" "$MODDIR/bin/vtee_elfpatch" \
           "$MODDIR/bin/vtee_rkpsign" "$MODDIR/bin/kmcli" \
           "$MODDIR/bin/vtee_ctl.sh" "$MODDIR/bin/vtee_autorenew_daemon.sh" 2>/dev/null || true
chmod 0644 "$MODDIR/lib64/"*.so* 2>/dev/null || true

for _dir in "$MODDIR/system/vendor/lib64" "$MODDIR/vendor/lib64" "$MODDIR/odm/lib64"; do
    [ -d "$_dir" ] || continue
    chmod 0755 "$_dir" 2>/dev/null || true
    chmod 0644 "$_dir/"*.so 2>/dev/null || true
    if command -v chcon >/dev/null 2>&1; then
        chcon u:object_r:vendor_file:s0 "$_dir/"*.so 2>/dev/null || true
    fi
done

for _xdir in \
    "$MODDIR/odm/etc/permissions" \
    "$MODDIR/odm/etc/vintf/manifest" \
    "$MODDIR/system/vendor/etc/permissions" \
    "$MODDIR/system/vendor/etc/vintf/manifest" \
    "$MODDIR/vendor/etc/permissions" \
    "$MODDIR/vendor/etc/vintf/manifest"; do
    [ -d "$_xdir" ] || continue
    chmod 0755 "$_xdir" 2>/dev/null || true
    chmod 0644 "$_xdir/"*.xml 2>/dev/null || true
    if command -v chcon >/dev/null 2>&1; then
        chcon u:object_r:vendor_configs_file:s0 "$_xdir/"*.xml 2>/dev/null || true
    fi
done

exit 0
