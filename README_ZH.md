# vtee-host（Host-OS 通用版）

[English](README.md) | **简体中文** | [Русский](README_RU.md)

> **免责声明**
> 本项目及预编译发行版模块按原样提供，**不保证**能在你的设备、内核或系统上正常使用。不同厂商设备的 KeyMint HAL 版本、ELF 段结构、SELinux 策略和 StrongBox 实现存在差异。完整源码已随仓库提供，可按自身机型自行修改并重新编译。

---

## 1. 项目简介

`vtee-host` 是 `gunyah-vtee` 的 **Host-OS 通用分支**。它彻底移除了 AVF / Gunyah EL2 虚拟机（`crosvm` + `microdroid_kernel` + `AF_VSOCK`）依赖，将虚拟 TEE 签发服务改为原生 Host 守护进程 `vtee_hostd`，通过 Linux 抽象命名空间 `AF_UNIX` 套接字（`@km_ipc_svc`）与厂商 HAL 通信。

相比 EL2 版的核心变化：
- **设备兼容性大幅提升**：不再要求 `/dev/gunyah`、`/dev/kvm`、`/dev/vhost-vsock`、`crosvm` 或 AVF，面向所有使用 AIDL KeyMint HAL 的 **ARM64 Android 12–16** 设备（高通 / 天玑 / 猎户座 / Tensor / 展锐）。
- **保持零 `ptrace`、零 Zygisk、零 `keystore2` 注入**：沿用进程内 Vendor KeyMint / RKP / Soter NDK 动态库 ELF 劫持（`libvtee_hal_shim.so`，零 `libcrypto` 依赖）。
- **端侧纯 C 动态 ELF 修补器（`vtee_elfpatch`）**：模块刷入阶段（`customize.sh`）直接读取并修补目标机原厂 `/vendor/lib64/android.hardware.security.keymint-V*-ndk.so`（V1–V4）、`rkp-V*-ndk.so` 及可选 `soter-V*-ndk.so`，手机端无需 Python 或编译器。
- **Host-OS 通信加固**：
  - 使用抽象命名空间 `AF_UNIX`（`@km_ipc_svc`），磁盘无任何 socket 文件残留。
  - 每次连接强制校验 `SO_PEERCRED`：普通与隔离 App（`uid >= 10000`）直接断开；系统与厂商 HAL UID（`uid < 10000`，兼容 `system` `1000`、`keystore` `1017` 及 `2910` 等 OEM StrongBox UID）允许签名调用；配置/导入/关停等管理操作严格仅允许 `uid == 0`。
  - 进程启动设置 `PR_SET_DUMPABLE=0` 与 `umask(0077)`，降低内存转储风险。
- **更低延迟与内存开销**：实测 `ping` RTT 约 `0.08ms`（EL2 VSOCK 约 `3.2ms`），常驻内存约 `8MB RSS`（省去 128MB 虚拟机与 `crosvm`）。
- **多 Root 框架通用包**：兼容 **KernelSU**、**KernelSU Next**（含 `meta-nomount`）、**Magisk** 与 **APatch**，内置 React 19 + Tailwind CSS v4 WebUI。

---

## 2. 架构流程

```text
应用 / 系统框架
   │  Binder IPC
   ▼
keystore2（保持原样，不注入）
   │  AIDL IKeyMintDevice（V1–V4 事务码稳定）/ IRemotelyProvisionedComponent
   ▼
Vendor HAL 进程（高通 / 天玑 / 三星 / Pixel 的 KeyMint / StrongBox / Soter）
   ├─ 刷入时由 vtee_elfpatch 动态修补的 *-V*-ndk.so
   ├─ libvtee_hal_shim.so（仅链接 libbinder_ndk + liblog + libc + libdl）
   │     ├─ 剥离 attestation challenge -> 真实硬件生成密钥对并提取 SPKI
   │     └─ 连接抽象命名空间 AF_UNIX 套接字 @km_ipc_svc
   ▼
vtee_hostd（root 守护进程，PR_SET_DUMPABLE=0，约 8MB RSS）
   ├─ SO_PEERCRED 鉴权：拒绝 uid >= 10000；管理指令仅放行 uid == 0
   ├─ OpenSSL 3（模块自带 libcrypto.so.3，经 $ORIGIN/../lib64 加载，零外部依赖）
   ├─ 签发 X.509 Key Attestation 叶证书（OID 1.3.6.1.4.1.11129.2.1.17）
   ├─ 写入 RootOfTrust（verifiedBootKey, deviceLocked=TRUE, VERIFIED）
   ├─ 支持 StrongBox SubCA、VTAK 密封、Soter、按包名白名单
   └─ 返回证书链给 HAL Shim
```

### 与 EL2 版（`gunyah-vtee`）对比
| 维度 | `gunyah-vtee`（EL2 版） | `vtee-host`（Host-OS 版） |
| :--- | :--- | :--- |
| 私钥隔离边界 | EL2 受保护虚拟机独立物理页 | Host root 进程内存（`PR_SET_DUMPABLE=0` + `SO_PEERCRED`） |
| Hypervisor / AVF 要求 | 需要（`/dev/gunyah` + `crosvm` + `microdroid_kernel`） | **不需要** |
| 厂商库修补方式 | 按机型预修补 | **刷入时由纯 C `vtee_elfpatch` 动态修补原厂库** |
| 典型延迟 / 内存 | ~`3.2ms` / `128MB` VM | ~`0.08ms` / ~`8MB` RSS |
| Root 管理器 | KernelSU | KernelSU / KernelSU Next / Magisk / APatch |

---

## 3. 兼容性与限制

- **支持范围**：ARM64（`aarch64`）Android 12–16，且 KeyMint HAL 使用 `android.hardware.security.keymint-V{1,2,3,4}-ndk.so` 的设备。
- **不支持**：
  - 纯 32 位（`armeabi-v7a`）设备。
  - 仅包含旧版 HIDL Keymaster 3/4、无 AIDL `keymint-V*-ndk.so` 的老系统。
- **高通 QTEE RKP 自签（`vtee_rkpsign` + `kmcli`）**：检测到 `/vendor/lib64/libkeymasterdeviceutils.so` 时自动启用；非高通芯片会自动提示跳过，需自行放置 `/data/adb/tricky_store/keybox.xml`。
- **可选 `rkpvb2.ko`**：源码保留在 `02_rkpvb2_lkm/` 供参考，因强绑定内核 BTF 偏移与 kCFI 哈希，未打包进通用发行版模块。

---

## 4. 安装方法（发行版模块）

1. 在 [Releases](https://github.com/YESUBLunlock/vtee-host/releases) 下载 `vtee_host_v1.0_arm64_module.zip`。
2. **如本机原先装有 `gunyah_vtee`**：请先停用/卸载 `gunyah_vtee` 并重启，确保 `/vendor/lib64/*.so` 恢复为未修补原厂文件（`customize.sh` 检测到已修补库时会以退出码 `3` 安全中止，防止二次修补）。
3. 在 **KernelSU / KernelSU Next / Magisk / APatch** 中刷入该 zip。
   安装期间 `customize.sh` 会自动执行：
   - 扫描运行中的 `*keymint*` / `*strongbox*` / `*soter*` 进程 `/proc/<pid>/maps`（失败时回退扫描 `/vendor/lib64/`），定位本机实际使用的 `*-V*-ndk.so`。
   - 调用 `vtee_elfpatch` 对原厂库动态打补丁（支持 `inplace_dynamic` -> `reloc_relro` 页扩展 -> `reloc_load1` 三级回退）。
   - 读取实时 HAL 进程 `/proc/<pid>/attr/current`，自动把厂商自定义 SELinux 域补入 `sepolicy.rule`。
4. 将凭据文件放到 `/data/adb/tricky_store/`：
   - `keybox.xml`（非高通自签场景必需）
   - `security_patch.txt`（可选，例如 `all=2026-11-01`）
   - `boot_key.bin` / `boot_hash.bin`（可选；`boot_hash` 缺失时自动回退读取 `ro.boot.vbmeta.digest`）
5. 重启手机即可生效。

---

## 5. 目录结构

```text
.
├── 01_host_vtee/
│   ├── vtee_hostd.c            # Host-OS AF_UNIX 守护进程（SO_PEERCRED + PR_SET_DUMPABLE=0）
│   ├── vtee_proto.h            # 二进制 RPC 协议 v8 与抽象 AF_UNIX 辅助函数
│   ├── libvtee_hal_shim.c      # 零 libcrypto 的 KeyMint / RKP / Soter HAL 拦截库
│   ├── km_parcel.h             # AIDL IKeyMintDevice Parcel 编解码与 SPKI 提取
│   ├── rkpvb2_der.h            # RKP cert[1] DER/CBOR 修补工具头文件
│   ├── vtee_elfpatch.c         # 零依赖纯 C ARM64 ELF64 动态补丁器（三级回退）
│   ├── vtee_client.c           # AF_UNIX 探测 / 签发自检 / 安全关停工具
│   ├── vtee_provision.c        # 配置、keybox、RoT、白名单与补丁名单下发工具
│   ├── vtee_kbinfo.c           # Keybox 与 RKP 元数据解析器（JSON）
│   ├── test_shim_dlopen.c      # Bionic linker64 加载验证工具
│   └── build.sh                # 编译并清除构建机 RUNPATH 残留
├── 02_rkpvb2_lkm/              # 可选内核级 RKP LKM 源码（未打入通用包）
├── 03_rkp_signer/
│   ├── vtee_rkpsign.c          # 可选高通 QTEE RKP keybox.xml 自签器
│   ├── kmcli.c                 # 高通 KeymasterUtils::send_cmd(0x3122) 封装
│   ├── vtee_ctl.sh             # WebUI 与命令行统一控制后端
│   ├── vtee_autorenew_daemon.sh# 后台定期检查与自动续签守护脚本（6h 巡检 / 12h 冷却）
│   └── build_rkpsign.sh
├── 04_webui_src/               # React 19 + TypeScript + Tailwind CSS v4 WebUI 源码
├── 05_ksu_module/              # META-INF（Magisk）、customize.sh、sepolicy.rule、启动脚本、webroot/
├── build_all.sh                # 一键构建并打包通用模块 zip
└── BUILD_FROM_SCRATCH.md       # 简明技术构建说明
```

---

## 6. 从源码自行构建

```bash
# 需要 ARM64 clang/lld、OpenSSL 3（libcrypto.so.3）、python3、zip（重编前端需 node/npm）
bash build_all.sh
```

生成的通用刷机包位于：`dist/vtee_host_v1.0_arm64_module.zip`。
构建过程会自动清理所有二进制中的构建机 `RUNPATH`（仅 `libcrypto.so.3` 使用方保留 `$ORIGIN/../lib64`，其余二进制无任何 `RUNPATH`）。

---

## 7. 常用命令行管理

```bash
CTL=/data/adb/modules/vtee_host/bin/vtee_ctl.sh

# 查看完整 JSON 状态（守护进程延迟、RSS、凭据、开关、自动续签）
$CTL status

# 直接测试守护进程连通与本地模拟签发验证
/data/adb/modules/vtee_host/bin/vtee_client ping
/data/adb/modules/vtee_host/bin/vtee_client attest tee

# 修改 /data/adb/tricky_store/* 后热重载配置与凭据
$CTL reprovision

# 配置按应用白名单（留空或 ALL 表示所有应用走 vTEE）
$CTL set-allowlist com.google.android.gms,io.github.vvb2060.keyattestation

# 隐藏 StrongBox / 开关 RKP 透传
$CTL set-hide-sb 1
$CTL set-rkp-pass 0

# 仅高通机型：调用 QTEE 自签新 RKP keybox.xml 并开启自动续签
$CTL rkp-sign
$CTL set-auto-renew 1 2
```

---

## 8. 排错与恢复

- **查看日志**：
  - 模块启动与 HAL 接管日志：`/data/adb/vtee_host/boot.log`
  - 守护进程日志：`/data/adb/vtee_host/daemon.log`
  - HAL 拦截日志：`logcat -d -s vtee_hal_shim`
- **检查哪些 HAL 进程已加载 `libvtee_hal_shim.so`**：
  ```bash
  for p in /proc/[0-9]*; do
    grep -q libvtee_hal_shim "$p/maps" 2>/dev/null && echo "${p##*/}: $(tr '\0' ' ' < "$p/cmdline")"
  done
  ```
- **排查自定义 OEM HAL 的 SELinux 拦截**：执行 `dmesg | grep -i avc | grep -iE 'keymint|strongbox|unix_stream_socket'`，将报错的源域添加到 `/data/adb/modules/vtee_host/sepolicy.rule` 后重启。
- **完全恢复**：在 Root 管理器停用或卸载 `vtee_host` 并重启即可；原厂 `/vendor` 分区文件不会被永久改动。
