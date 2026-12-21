# vtee-host (Host-OS Universal Edition)

**English** | [简体中文](README_ZH.md) | [Русский](README_RU.md)

> **Disclaimer**
> This project and its prebuilt release module are provided **as-is**, with **no guarantee** that they will work properly on your device, kernel, or ROM. Android OEMs vary in KeyMint HAL versions, vendor ELF layouts, SELinux policies, and StrongBox implementations. Complete source code is provided so you can inspect, adapt, and rebuild it for your own device.

---

## 1. Overview

`vtee-host` is the **Host-OS universal fork** of `gunyah-vtee`. It removes the AVF / Gunyah EL2 VM (`crosvm` + `microdroid_kernel` + `AF_VSOCK`) dependency completely and runs the Virtual TEE attestation engine as a lightweight native daemon (`vtee_hostd`) directly in Host OS over a Linux abstract `AF_UNIX` socket (`@km_ipc_svc`).

Key improvements over the EL2 edition:
- **Wide device compatibility**: Works without `/dev/gunyah`, `/dev/kvm`, `/dev/vhost-vsock`, `crosvm`, or AVF — targets any **ARM64 Android 12–16** device using an AIDL KeyMint HAL (Qualcomm, MediaTek, Exynos, Tensor, Unisoc).
- **Zero-`ptrace`, zero-Zygisk, zero-`keystore2` injection**: Preserves the exact in-process Vendor KeyMint / RKP / Soter NDK ELF shim (`libvtee_hal_shim.so`, zero `libcrypto` dependency).
- **On-device pure-C ELF64 patcher (`vtee_elfpatch`)**: Dynamically patches the target device's own stock `/vendor/lib64/android.hardware.security.keymint-V*-ndk.so` (V1–V4), `rkp-V*-ndk.so`, and optional `soter-V*-ndk.so` during module installation (`customize.sh`) with zero Python or compiler requirement on the phone.
- **Hardened Host-OS IPC**:
  - Uses abstract Linux `AF_UNIX` socket `@km_ipc_svc` (zero filesystem footprint).
  - Enforces `SO_PEERCRED` on every connection: blocks all third-party/isolated apps (`uid >= 10000`), permits HAL UIDs (`uid < 10000`, covering `system` `1000`, `keystore` `1017`, vendor StrongBox UIDs such as `2910`) for signing ops, and restricts configuration / provisioning / shutdown strictly to `uid == 0`.
  - Runs with `PR_SET_DUMPABLE=0` and `umask(0077)` to protect in-memory CA keys.
- **Fast & lightweight**: Measured `0.08ms` ping RTT (vs ~`3.2ms` over Gunyah VSOCK) and ~`8MB` RSS (vs `128MB` VM + `crosvm`).
- **Multi-framework module**: Installs cleanly on **KernelSU**, **KernelSU Next** (including `meta-nomount`), **Magisk**, and **APatch**, with React 19 + Tailwind CSS v4 WebUI included.

---

## 2. Architecture

```text
App / Framework
   │  Binder IPC
   ▼
keystore2 (untouched, uninjected)
   │  AIDL IKeyMintDevice (V1–V4 ABI-stable txns) / IRemotelyProvisionedComponent
   ▼
Vendor HAL Process (Qualcomm / MediaTek / Samsung / Pixel KeyMint / StrongBox / Soter)
   ├─ Dynamically patched *-V*-ndk.so (via vtee_elfpatch in customize.sh)
   ├─ libvtee_hal_shim.so (links libbinder_ndk + liblog + libc + libdl only)
   │     ├─ Strips attestation challenge -> real HW generates keypair + SPKI
   │     └─ Connects over abstract AF_UNIX socket @km_ipc_svc
   ▼
vtee_hostd (root daemon, PR_SET_DUMPABLE=0, ~8MB RSS)
   ├─ SO_PEERCRED gate: uid >= 10000 rejected; admin ops strictly uid == 0
   ├─ OpenSSL 3 (bundled libcrypto.so.3 via $ORIGIN/../lib64, zero host deps)
   ├─ Signs X.509 Key Attestation leaf (OID 1.3.6.1.4.1.11129.2.1.17)
   ├─ Builds RootOfTrust (verifiedBootKey, deviceLocked=TRUE, VERIFIED)
   ├─ Optional StrongBox SubCA, VTAK sealing, Soter, per-app allowlist
   └─ Returns signed certificate chain to HAL shim
```

### Trade-offs vs EL2 (`gunyah-vtee`)
| Aspect | `gunyah-vtee` (EL2) | `vtee-host` (Host-OS) |
| :--- | :--- | :--- |
| Key memory isolation | EL2 Protected VM physical pages | Host root daemon memory (`PR_SET_DUMPABLE=0`, `SO_PEERCRED`) |
| Hypervisor / AVF needed | Yes (`/dev/gunyah` + `crosvm` + `microdroid_kernel`) | **No** |
| Vendor library patching | Pre-patched per device | **Automatic at install via pure-C `vtee_elfpatch`** |
| Ping RTT / RAM footprint | ~`3.2ms` / `128MB` VM | ~`0.08ms` / ~`8MB` RSS |
| Root managers | KernelSU | KernelSU / KernelSU Next / Magisk / APatch |

---

## 3. Compatibility & Limitations

- **Supported**: ARM64 (`aarch64`) Android 12–16 devices whose KeyMint HAL uses `android.hardware.security.keymint-V{1,2,3,4}-ndk.so`.
- **Not supported**:
  - 32-bit-only (`armeabi-v7a`) devices.
  - Legacy HIDL-only Keymaster 3/4 devices that have no AIDL `keymint-V*-ndk.so`.
- **Qualcomm QTEE RKP self-signer (`vtee_rkpsign` + `kmcli`)**: Bundled and auto-enabled when `/vendor/lib64/libkeymasterdeviceutils.so` is present; gracefully skipped on non-Qualcomm SoCs (provide your own `/data/adb/tricky_store/keybox.xml`).
- **Optional `rkpvb2.ko`**: Source is retained in `02_rkpvb2_lkm/` for reference, NOT included in the universal release zip because it requires per-kernel BTF struct offsets and kCFI hashes.

---

## 4. Installation (Release Module)

1. Download `vtee_host_v1.0_arm64_module.zip` from [Releases](https://github.com/YESUBLunlock/vtee-host/releases).
2. **Important if migrating from `gunyah_vtee`**: Disable/remove `gunyah_vtee` and reboot first so stock unpatched `/vendor/lib64/*.so` libraries are visible (`customize.sh` aborts cleanly with exit code `3` if a library is already patched).
3. Flash the zip in **KernelSU / KernelSU Next / Magisk / APatch**.
   During install, `customize.sh` automatically:
   - Inspects running `*keymint*` / `*strongbox*` / `*soter*` `/proc/<pid>/maps` (with `/vendor/lib64/` fallback) to find your device's exact `*-V*-ndk.so` libraries.
   - Patches them in-place into the module overlay using `vtee_elfpatch` (3-tier placement: `inplace_dynamic` -> `reloc_relro` with safe page-aligned `p_memsz` bump -> `reloc_load1`).
   - Collects live HAL SELinux domains from `/proc/<pid>/attr/current` and appends exact `unix_stream_socket` rules to `sepolicy.rule`.
4. Place your attestation credentials under `/data/adb/tricky_store/`:
   - `keybox.xml` (required unless using Qualcomm self-signer)
   - `security_patch.txt` (optional, e.g. `all=2026-11-01`)
   - `boot_key.bin` / `boot_hash.bin` (optional; `boot_hash` falls back to `ro.boot.vbmeta.digest`)
5. Reboot.

---

## 5. Repository Layout

```text
.
├── 01_host_vtee/
│   ├── vtee_hostd.c            # Host-OS AF_UNIX daemon with SO_PEERCRED & PR_SET_DUMPABLE=0
│   ├── vtee_proto.h            # Binary RPC protocol v8 + abstract AF_UNIX helpers
│   ├── libvtee_hal_shim.c      # Zero-libcrypto KeyMint / RKP / Soter HAL Binder interposer
│   ├── km_parcel.h             # AIDL IKeyMintDevice parcel codec & X.509 SPKI extractor
│   ├── rkpvb2_der.h            # RKP cert[1] DER/CBOR patcher
│   ├── vtee_elfpatch.c         # Zero-dep pure-C ARM64 ELF64 patcher (3-tier fallback)
│   ├── vtee_client.c           # AF_UNIX ping / attest / shutdown verifier
│   ├── vtee_provision.c        # Config, keybox, RoT, allowlist & patchlist provisioner
│   ├── vtee_kbinfo.c           # Keybox & RKP metadata inspector (JSON)
│   ├── test_shim_dlopen.c      # Bionic linker64 dlopen verifier
│   └── build.sh                # Builds binaries and scrubs host RUNPATHs
├── 02_rkpvb2_lkm/              # Optional kernel-specific RKP LKM source (not in universal zip)
├── 03_rkp_signer/
│   ├── vtee_rkpsign.c          # Optional Qualcomm QTEE RKP keybox.xml signer
│   ├── kmcli.c                 # Qualcomm KeymasterUtils::send_cmd(0x3122) CLI
│   ├── vtee_ctl.sh             # Unified backend CLI for WebUI & shell
│   ├── vtee_autorenew_daemon.sh# Periodic RKP expiry watcher (6h interval / 12h cooldown)
│   └── build_rkpsign.sh
├── 04_webui_src/               # React 19 + TypeScript + Tailwind CSS v4 WebUI source
├── 05_ksu_module/              # META-INF (Magisk), customize.sh, sepolicy.rule, boot scripts, webroot/
├── build_all.sh                # End-to-end build & universal zip packager
└── BUILD_FROM_SCRATCH.md       # Quick technical reference
```

---

## 6. Building from Scratch

```bash
# Requires ARM64 clang/lld, OpenSSL 3 (libcrypto.so.3), python3, zip, and optionally node/npm
bash build_all.sh
```

Output flashable module: `dist/vtee_host_v1.0_arm64_module.zip`.
All binaries have build-host `RUNPATH` entries scrubbed (`$ORIGIN/../lib64` only for `libcrypto.so.3` consumers; zero `RUNPATH` on `libvtee_hal_shim.so`, `vtee_elfpatch`, `vtee_rkpsign`, `kmcli`).

---

## 7. CLI & Verification

```bash
CTL=/data/adb/modules/vtee_host/bin/vtee_ctl.sh

# Check daemon & keybox JSON status
$CTL status

# Direct daemon ping & self-attestation check
/data/adb/modules/vtee_host/bin/vtee_client ping
/data/adb/modules/vtee_host/bin/vtee_client attest tee

# Hot-reload config/keybox after editing /data/adb/tricky_store/*
$CTL reprovision

# Per-app allowlist (empty or ALL = all apps)
$CTL set-allowlist com.google.android.gms,io.github.vvb2060.keyattestation

# Hide StrongBox / toggle RKP passthrough
$CTL set-hide-sb 1
$CTL set-rkp-pass 0

# Qualcomm only: mint fresh RKP keybox.xml & enable auto-renewal
$CTL rkp-sign
$CTL set-auto-renew 1 2
```

---

## 8. Troubleshooting & Recovery

- **Logs**:
  - Module boot & HAL handoff: `/data/adb/vtee_host/boot.log`
  - Daemon stdout/stderr: `/data/adb/vtee_host/daemon.log`
  - HAL shim logcat: `logcat -d -s vtee_hal_shim`
- **Check if `libvtee_hal_shim.so` is loaded**:
  ```bash
  for p in /proc/[0-9]*; do
    grep -q libvtee_hal_shim "$p/maps" 2>/dev/null && echo "${p##*/}: $(tr '\0' ' ' < "$p/cmdline")"
  done
  ```
- **SELinux denial on a custom OEM HAL**: Check `dmesg | grep -i avc | grep -iE 'keymint|strongbox|unix_stream_socket'` and add the reported HAL source domain to `/data/adb/modules/vtee_host/sepolicy.rule`, then reboot.
- **Clean recovery**: Disable or remove `vtee_host` in your root manager and reboot; stock `/vendor` partitions are never modified permanently.
