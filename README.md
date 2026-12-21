# vtee-host (Host-OS Edition)

**English** | [简体中文](README_ZH.md) | [Русский](README_RU.md)

> [!IMPORTANT]
> **Not guaranteed to work out of the box on your device or ROM. Full source code is provided so you can modify and rebuild it yourself.**
> (KeyMint HAL versions, vendor ELF layouts, SELinux policies, and StrongBox setups vary by device.)

---

## 1. What This Is

`vtee-host` is the Host-OS branch of `gunyah-vtee`. Instead of booting a Gunyah EL2 VM (`crosvm` + `microdroid_kernel` + `AF_VSOCK`), it runs the attestation signer (`vtee_hostd`) as a normal root daemon in Host OS listening on a Linux abstract `AF_UNIX` socket (`@km_ipc_svc`).

> **Note on naming**: It keeps the `vtee` prefix from `gunyah-vtee` for protocol/script compatibility, but it is **not** a TEE or VM. There is no VM or hardware isolation here — the CA private key sits in regular root daemon memory (`vtee_hostd`), with basic `SO_PEERCRED` UID filtering and `PR_SET_DUMPABLE=0`. If you want VM separation from Host OS userspace, use [gunyah-vtee](https://github.com/YESUBLunlock/gunyah-vtee).

Main differences from the EL2 branch:
- **No AVF / Gunyah / KVM / `crosvm` needed**: Can work on more ARM64 Android 12–16 devices that use an AIDL KeyMint HAL (Qualcomm, MediaTek, Exynos, Tensor, etc.).
- **Same HAL shim approach**: Still hooks inside the vendor KeyMint / RKP / Soter HAL process via `libvtee_hal_shim.so` (no `ptrace`, no Zygisk, no `keystore2` injection, no `libcrypto` inside the shim).
- **Patches stock libraries on install**: Ships a small C ELF64 patcher (`vtee_elfpatch`, links `libc` + `libdl` only) so `customize.sh` patches your own phone's stock `/vendor/lib64/android.hardware.security.keymint-V*-ndk.so` (V1–V4), `rkp-V*-ndk.so`, and optional `soter-V*-ndk.so` directly during flash — no Python or compiler needed on the phone.
- **Socket access checks**: Uses abstract `AF_UNIX` `@km_ipc_svc` (no socket file on disk), checks `SO_PEERCRED` on every connection (drops `uid >= 10000`, allows HAL UIDs `< 10000` such as `1000`/`1017`/`2910` for signing, restricts config/provision/shutdown to `uid == 0`), and sets `PR_SET_DUMPABLE=0`.
- **Lower overhead**: ~`0.08ms` ping RTT and ~`8MB` RSS (compared to ~`3.2ms` RTT and a `128MB` VM for Gunyah).
- **Module installer**: Supports KernelSU, KernelSU Next (including `meta-nomount`), Magisk, and APatch, with the WebUI included.

---

## 2. Data Flow

```text
App / Framework
   │  Binder
   ▼
keystore2 (unmodified)
   │  AIDL IKeyMintDevice (V1–V4) / IRemotelyProvisionedComponent
   ▼
Vendor HAL (KeyMint / StrongBox / Soter)
   ├─ Stock *-V*-ndk.so patched by vtee_elfpatch during install
   ├─ libvtee_hal_shim.so (libbinder_ndk + liblog + libc + libdl)
   │     ├─ Strips attestation challenge -> stock HAL creates keypair + SPKI
   │     └─ Connects to abstract AF_UNIX socket @km_ipc_svc
   ▼
vtee_hostd (root daemon, ~8MB RSS)
   ├─ SO_PEERCRED check (reject uid >= 10000; admin ops uid == 0 only)
   ├─ OpenSSL 3 (bundled libcrypto.so.3 via $ORIGIN/../lib64)
   ├─ Signs X.509 attestation leaf (OID 1.3.6.1.4.1.11129.2.1.17)
   ├─ Writes RootOfTrust (verifiedBootKey, deviceLocked=TRUE, VERIFIED)
   ├─ Optional StrongBox SubCA, VTAK, Soter, per-app allowlist
   └─ Returns cert chain to HAL shim
```

### Quick comparison with `gunyah-vtee`
| Item | `gunyah-vtee` (EL2) | `vtee-host` (Host-OS) |
| :--- | :--- | :--- |
| Where CA key lives | Inside EL2 VM memory | Inside host root daemon memory (`PR_SET_DUMPABLE=0`) |
| Needs AVF / Gunyah / KVM | Yes | No |
| Vendor `.so` patching | Pre-patched per ROM | Patched at install time by `vtee_elfpatch` |
| Measured ping / RAM | ~`3.2ms` / `128MB` VM | ~`0.08ms` / ~`8MB` RSS |
| Root managers | KernelSU | KernelSU / KernelSU Next / Magisk / APatch |

---

## 3. Compatibility & Limits

- **Target**: ARM64 (`aarch64`) Android 12–16 with AIDL `android.hardware.security.keymint-V{1,2,3,4}-ndk.so`.
- **Will not work on**: 32-bit-only devices, or older HIDL-only Keymaster 3/4 ROMs without AIDL KeyMint NDK libs.
- **Qualcomm RKP self-signer (`vtee_rkpsign` + `kmcli`)**: Only works if `/vendor/lib64/libkeymasterdeviceutils.so` exists; skipped on other SoCs (put your own `keybox.xml` in `/data/adb/tricky_store/`).
- **Optional `rkpvb2.ko`**: Source is in `02_rkpvb2_lkm/` for reference, not bundled in the zip because it depends on exact kernel BTF offsets and kCFI hashes.

---

## 4. Install

1. Download `vtee_host_v1.0_arm64_module.zip` from [Releases](https://github.com/YESUBLunlock/vtee-host/releases).
2. If `gunyah_vtee` was installed before, disable/remove it and reboot first so original `/vendor/lib64/*.so` files are exposed (`customize.sh` stops with exit code `3` if a file is already patched).
3. Flash the zip in KernelSU / KernelSU Next / Magisk / APatch.
   `customize.sh` scans running `*keymint*` / `*strongbox*` / `*soter*` `/proc/<pid>/maps` (falling back to `/vendor/lib64/`), patches the matching `*-V*-ndk.so` files with `vtee_elfpatch`, and adds detected HAL SELinux domains to `sepolicy.rule`.
4. Put your files under `/data/adb/tricky_store/`:
   - `keybox.xml`
   - `security_patch.txt` (optional, e.g. `all=2026-11-01`)
   - `boot_key.bin` / `boot_hash.bin` (optional; `boot_hash` falls back to `ro.boot.vbmeta.digest`)
5. Reboot.

---

## 5. Layout

```text
.
├── 01_host_vtee/
│   ├── vtee_hostd.c            # Host-OS AF_UNIX daemon (SO_PEERCRED + PR_SET_DUMPABLE=0)
│   ├── vtee_proto.h            # Binary RPC protocol v8 + abstract AF_UNIX helpers
│   ├── libvtee_hal_shim.c      # Vendor HAL Binder shim
│   ├── km_parcel.h             # AIDL IKeyMintDevice parcel codec & SPKI extractor
│   ├── rkpvb2_der.h            # RKP cert[1] DER/CBOR patcher
│   ├── vtee_elfpatch.c         # C ARM64 ELF64 patcher (inplace / RELRO / LOAD[1] fallback)
│   ├── vtee_client.c           # AF_UNIX ping / attest / shutdown tool
│   ├── vtee_provision.c        # Config, keybox, RoT, allowlist & patchlist loader
│   ├── vtee_kbinfo.c           # Keybox & RKP metadata JSON tool
│   ├── test_shim_dlopen.c      # linker64 dlopen test helper
│   └── build.sh                # Compiles binaries and strips build-host RUNPATHs
├── 02_rkpvb2_lkm/              # Optional kernel LKM source (not in release zip)
├── 03_rkp_signer/              # Optional Qualcomm RKP signer, vtee_ctl.sh, auto-renew script
├── 04_webui_src/               # React + TypeScript + Tailwind WebUI source
├── 05_ksu_module/              # META-INF, customize.sh, sepolicy.rule, boot scripts, webroot/
├── build_all.sh                # Builds everything and packs the module zip
└── BUILD_FROM_SCRATCH.md       # Build notes
```

---

## 6. Build from Source

```bash
# Needs ARM64 clang/lld, OpenSSL 3 (libcrypto.so.3), python3, zip (node/npm for WebUI)
bash build_all.sh
```

Output zip: `dist/vtee_host_v1.0_arm64_module.zip`.

---

## 7. CLI & Troubleshooting

```bash
CTL=/data/adb/modules/vtee_host/bin/vtee_ctl.sh

$CTL status                                           # JSON status
/data/adb/modules/vtee_host/bin/vtee_client ping      # Check daemon
/data/adb/modules/vtee_host/bin/vtee_client attest tee
$CTL reprovision                                      # Reload /data/adb/tricky_store/*
$CTL set-allowlist pkg1,pkg2                          # Per-app list (ALL = all apps)
$CTL set-hide-sb 1                                    # Hide StrongBox
$CTL set-rkp-pass 0                                   # Block/allow RKP getHardwareInfo
$CTL rkp-sign                                         # Qualcomm only: mint RKP keybox.xml
$CTL set-auto-renew 1 2                               # Auto-renew when <= 2 days left
```

- **Logs**: `/data/adb/vtee_host/boot.log`, `/data/adb/vtee_host/daemon.log`, `logcat -d -s vtee_hal_shim`.
- **Check loaded shim**:
  ```bash
  for p in /proc/[0-9]*; do
    grep -q libvtee_hal_shim "$p/maps" 2>/dev/null && echo "${p##*/}: $(tr '\0' ' ' < "$p/cmdline")"
  done
  ```
- **SELinux issues on uncommon OEM HALs**: Check `dmesg | grep -i avc | grep -iE 'keymint|strongbox|unix_stream_socket'`, append the reported domain to `/data/adb/modules/vtee_host/sepolicy.rule`, and reboot.
- **Recovery**: Disable or uninstall `vtee_host` in your root manager and reboot. Stock `/vendor` files are untouched.

---

## License

Licensed under the [Mozilla Public License 2.0 (MPL-2.0)](LICENSE) (see [NOTICE](NOTICE)) — modifications to existing files must be shared under MPL-2.0 when distributed, with the source repository link retained; newly added separate files are not affected. Optional kernel module sources under `02_rkpvb2_lkm/` are GPL.

## Contact

- Email: [quadada819919@gmail.com](mailto:quadada819919@gmail.com)
