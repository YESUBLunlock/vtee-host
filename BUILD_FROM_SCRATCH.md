# vTEE Host Branch (`host-os`)

Host-OS fork of `gunyah_vtee`. Moves the attestation signer out of the Gunyah EL2 VM (`crosvm` + `microdroid_kernel` + `AF_VSOCK`) into a normal Host-OS root daemon (`vtee_hostd`) speaking the same binary protocol (`VTEE_PROTO_VER=8`) over a Linux abstract `AF_UNIX` socket (`@km_ipc_svc`) with `SO_PEERCRED` checks. (Note: no VM or TEE isolation in this branch — CA keys live in regular root daemon memory.)

## Key Differences vs `main` (EL2 Gunyah Branch)

| Dimension | `main` (EL2 Gunyah) | `host-os` (`vtee_host`) |
| :--- | :--- | :--- |
| Runtime | EL2 pVM (`crosvm` + `microdroid_kernel`, ~128MB RAM) | Native Host-OS daemon (`vtee_hostd`, ~2–4MB RSS) |
| IPC Transport | `AF_VSOCK` (`cid=10, port=5000`) | Abstract `AF_UNIX` (`@km_ipc_svc`, zero filesystem files) |
| Peer Isolation | EL2 VM boundary | `SO_PEERCRED` (`uid == 0` for admin ops, `uid < 10000` for HAL ops) + `PR_SET_DUMPABLE=0` |
| Hardware Requirement | Android 14–16 + AVF + `/dev/gunyah` + `/dev/vhost-vsock` | Any ARM64 Android 12–16 device with KeyMint AIDL HAL + KSU/Magisk/APatch |
| HAL Patching | Pre-patched OnePlus `.so` files in zip | Dynamic on-device patching during `customize.sh` via pure-C `vtee_elfpatch` |
| SELinux Rules | Hardcoded QTI/NXP `vsock_socket` | Generic `hal_keymint_server` + auto-detected OEM HAL domains (`unix_stream_socket`) |
| Typical Sign Latency | ~3.2 ms | < 1 ms |

## Directory Structure

- `01_host_vtee/`: `vtee_proto.h`, `vtee_hostd.c`, `libvtee_hal_shim.c`, `km_parcel.h`, `rkpvb2_der.h`, `vtee_client.c`, `vtee_provision.c`, `vtee_kbinfo.c`, `vtee_elfpatch.c`, `build.sh`
- `02_rkpvb2_lkm/`: Optional kernel-specific RKP `cert[1]` LKM (unchanged from `main`; requires per-kernel BTF/kCFI adaptation if used)
- `03_rkp_signer/`: Optional Qualcomm QTEE RKP self-signer (`vtee_rkpsign.c`, `kmcli.c`) + `vtee_ctl.sh` + `vtee_autorenew_daemon.sh`
- `04_webui_src/`: React 19 + Tailwind CSS v4 WebUI pointing to `/data/adb/modules/vtee_host/bin/vtee_ctl.sh`
- `05_ksu_module/`: Universal KSU/Magisk/APatch installer (`customize.sh`, `module.prop`, `sepolicy.rule`, `post-fs-data.sh`, `post-mount.sh`, `service.sh`, `boot-completed.sh`, `uninstall.sh`)
- `build_all.sh`: One-command build & universal module zip packager

## Build

```bash
bash build_all.sh
```

Output module zip: `dist/vtee_host_v1.0_arm64_module.zip`
