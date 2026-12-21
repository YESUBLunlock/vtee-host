# vtee-host (Host-OS Universal Edition)

Host-OS fork of `gunyah-vtee`. Moves the Virtual TEE daemon out of the Gunyah EL2 Protected VM into a hardened native Host-OS daemon (`vtee_hostd`) communicating over a Linux abstract `AF_UNIX` socket (`@km_ipc_svc`) guarded by `SO_PEERCRED` and `PR_SET_DUMPABLE=0`.

## Highlights

- **No AVF / Gunyah / KVM / `crosvm` required**: Compatible with ARM64 Android 12–16 devices using KeyMint AIDL HAL (Qualcomm, MediaTek, Exynos, Tensor).
- **Zero-`ptrace` Vendor HAL shim**: `libvtee_hal_shim.so` intercepts KeyMint / RKP / Soter NDK Binder calls in-process with zero `libcrypto` dependency.
- **On-device pure-C ELF64 patcher (`vtee_elfpatch`)**: Dynamically patches the target device's stock `/vendor/lib64/android.hardware.security.keymint-V*-ndk.so` (V1–V4), `rkp-V*-ndk.so`, and optional `soter-V*-ndk.so` during module installation (`customize.sh`), with automatic OEM HAL SELinux domain discovery.
- **Sub-millisecond IPC & low footprint**: ~`0.08ms` ping RTT, ~`8MB` RSS.
- **Universal installer**: Supports KernelSU, KernelSU Next, Magisk, and APatch, including React 19 + Tailwind CSS v4 WebUI and optional Qualcomm QTEE RKP self-signer.

## Layout

- `01_host_vtee/`: `vtee_hostd.c`, `vtee_proto.h`, `libvtee_hal_shim.c`, `km_parcel.h`, `rkpvb2_der.h`, `vtee_client.c`, `vtee_provision.c`, `vtee_kbinfo.c`, `vtee_elfpatch.c`, `build.sh`.
- `02_rkpvb2_lkm/`: Optional kernel-specific RKP `cert[1]` LKM source.
- `03_rkp_signer/`: Optional Qualcomm QTEE RKP self-signer (`vtee_rkpsign.c`, `kmcli.c`), `vtee_ctl.sh`, `vtee_autorenew_daemon.sh`.
- `04_webui_src/`: React 19 + TypeScript + Tailwind CSS v4 WebUI source.
- `05_ksu_module/`: Universal KSU/Magisk/APatch module installer (`META-INF/`, `customize.sh`, `sepolicy.rule`, `post-fs-data.sh`, `post-mount.sh`, `service.sh`, `boot-completed.sh`, `uninstall.sh`, `webroot/`).

## Build

```bash
bash build_all.sh
```

See [BUILD_FROM_SCRATCH.md](BUILD_FROM_SCRATCH.md) for details.

## Notice / 说明 / Предупреждение

**English:** This project and any prebuilt release modules are provided as-is with no guarantee that they will work properly on your device or ROM. Device compatibility varies across SoCs, kernels, vendor HAL implementations, and Android versions. Full source code is provided so you can inspect, adapt, and rebuild it yourself.

**中文：** 本项目及预编译发行版模块按原样提供，不保证能在你的设备或系统上正常使用（不同芯片、内核、厂商 HAL 及 Android 版本存在差异）。完整源码已全部提供，可按自身机型自行修改与编译。

**Русский:** Данный проект и любые предварительно собранные релизные модули предоставляются «как есть» без каких-либо гарантий корректной работы на вашем устройстве или прошивке. Совместимость зависит от SoC, ядра, реализации vendor HAL и версии Android. Полный исходный код предоставлен — вы можете самостоятельно внести изменения и пересобрать модуль под своё устройство.

