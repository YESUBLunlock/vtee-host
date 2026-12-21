# vtee-host（Host-OS 版）

[English](README.md) | **简体中文** | [Русский](README_RU.md)

> [!IMPORTANT]
> **不保证能在你的机型或系统上正常使用，但完整源码已全部提供，可以自己修改并重新编译。**
> （不同设备的 KeyMint HAL 版本、厂商库 ELF 结构、SELinux 策略和 StrongBox 实现存在差异。）

---

## 1. 这是什么

`vtee-host` 是 `gunyah-vtee` 拆出来的 Host-OS 分支。它不再起 Gunyah EL2 虚拟机（不要 `crosvm`、`microdroid_kernel` 和 `AF_VSOCK`），直接把签发程序 `vtee_hostd` 作为一个普通 root 后台进程跑在 Host OS 里，用 Linux 抽象命名空间 `AF_UNIX` 套接字（`@km_ipc_svc`）和厂商 HAL 通信。

> **关于命名**：这里只是沿用了上游 `gunyah-vtee` 的 `vtee` 协议与命名前缀，**并不是**真正的 TEE 或虚拟机。本分支没有虚拟机隔离，CA 私钥就放在普通 root 守护进程 `vtee_hostd` 的内存里，仅靠 `SO_PEERCRED` 和 `PR_SET_DUMPABLE=0` 做基础防护。如果需要虚拟机侧的隔离，请看 EL2 分支 [gunyah-vtee](https://github.com/YESUBLunlock/gunyah-vtee)。

和 EL2 版的主要区别：
- **不再依赖 AVF / Gunyah / KVM / `crosvm`**：只要是 ARM64 Android 12–16 且用 AIDL KeyMint HAL 的机器（高通、天玑、猎户座、Tensor 等）都有机会跑通。
- **沿用同样的 HAL 拦截方式**：依然在厂商 KeyMint / RKP / Soter HAL 进程内通过 `libvtee_hal_shim.so` 拦截（不用 `ptrace`，不用 Zygisk，不改 `keystore2`，shim 本身不依赖 `libcrypto`）。
- **安装时现场修补原厂库**：模块里带了一个 C 写的 ELF64 补丁工具 `vtee_elfpatch`（只链接 `libc` 和 `libdl`），刷入时由 `customize.sh` 自动查找并修补当前手机的原厂 `/vendor/lib64/android.hardware.security.keymint-V*-ndk.so`（V1–V4）、`rkp-V*-ndk.so` 和可选 `soter-V*-ndk.so`，手机端不需要 Python 或编译器。
- **套接字权限限制**：用抽象 `AF_UNIX` `@km_ipc_svc`（磁盘上不生成 socket 文件），每次连接检查 `SO_PEERCRED`（普通 App `uid >= 10000` 直接拒掉，系统与厂商 HAL UID `< 10000` 如 `1000`/`1017`/`2910` 放行签发，配置/导入/退出只允许 `uid == 0`），并开了 `PR_SET_DUMPABLE=0`。
- **开销更小**：实测 `ping` 延迟约 `0.08ms`、常驻约 `8MB` RSS（对比 EL2 版的 ~`3.2ms` 与 `128MB` VM）。
- **模块格式**：支持 KernelSU、KernelSU Next（含 `meta-nomount`）、Magisk、APatch，带 WebUI。

---

## 2. 调用流程

```text
应用 / 框架
   │  Binder
   ▼
keystore2（不改动）
   │  AIDL IKeyMintDevice（V1–V4）/ IRemotelyProvisionedComponent
   ▼
厂商 HAL 进程（KeyMint / StrongBox / Soter）
   ├─ 刷入时由 vtee_elfpatch 修补的原厂 *-V*-ndk.so
   ├─ libvtee_hal_shim.so（只链接 libbinder_ndk + liblog + libc + libdl）
   │     ├─ 剥掉 attestation challenge -> 原厂 HAL 生成密钥对并提取 SPKI
   │     └─ 连接抽象 AF_UNIX 套接字 @km_ipc_svc
   ▼
vtee_hostd（root 守护进程，约 8MB RSS）
   ├─ SO_PEERCRED 校验（拒绝 uid >= 10000；管理指令只放行 uid == 0）
   ├─ OpenSSL 3（自带 libcrypto.so.3，通过 $ORIGIN/../lib64 加载）
   ├─ 签发 X.509 Attestation 叶证书（OID 1.3.6.1.4.1.11129.2.1.17）
   ├─ 写入 RootOfTrust（verifiedBootKey, deviceLocked=TRUE, VERIFIED）
   ├─ 可选 StrongBox SubCA、VTAK、Soter、按应用白名单
   └─ 返回证书链给 HAL shim
```

### 和 `gunyah-vtee` 的对比
| 项目 | `gunyah-vtee`（EL2 版） | `vtee-host`（Host-OS 版） |
| :--- | :--- | :--- |
| 私钥存放位置 | EL2 虚拟机内存中 | Host root 守护进程内存中（`PR_SET_DUMPABLE=0`） |
| 是否需要 AVF / Gunyah / KVM | 需要 | 不需要 |
| 厂商 `.so` 修补方式 | 按机型提前修补 | 刷入时由 `vtee_elfpatch` 现场修补 |
| 实测延迟 / 内存 | ~`3.2ms` / `128MB` VM | ~`0.08ms` / ~`8MB` RSS |
| Root 管理器 | KernelSU | KernelSU / KernelSU Next / Magisk / APatch |

---

## 3. 适用范围与限制

- **适用**：ARM64（`aarch64`）Android 12–16，系统带 AIDL 版 `android.hardware.security.keymint-V{1,2,3,4}-ndk.so`。
- **不适用**：纯 32 位机器，或只有旧版 HIDL Keymaster 3/4、没有 AIDL KeyMint NDK 库的老系统。
- **高通 QTEE RKP 自签（`vtee_rkpsign` + `kmcli`）**：仅当 `/vendor/lib64/libkeymasterdeviceutils.so` 存在时可用；非高通机器会自动跳过，把外部 `keybox.xml` 放到 `/data/adb/tricky_store/` 即可。
- **可选 `rkpvb2.ko`**：源码留在 `02_rkpvb2_lkm/` 里参考，没有放进发行版模块包，因为它绑死内核 BTF 偏移和 kCFI 哈希。

---

## 4. 安装步骤

1. 到 [Releases](https://github.com/YESUBLunlock/vtee-host/releases) 下载 `vtee_host_v1.0_arm64_module.zip`。
2. 如果之前装过 `gunyah_vtee`，先停用或卸载并重启一次，让 `/vendor/lib64/*.so` 恢复原厂状态（如果检测到已修补的库，`customize.sh` 会返回 `3` 中止安装）。
3. 在 KernelSU / KernelSU Next / Magisk / APatch 里刷入压缩包。
   `customize.sh` 会自动扫描运行中的 `*keymint*` / `*strongbox*` / `*soter*` 进程 `/proc/<pid>/maps`（扫描不到再回退找 `/vendor/lib64/`），用 `vtee_elfpatch` 修补对应原厂库，并把当前 HAL 的 SELinux 域补到 `sepolicy.rule`。
4. 把凭据放进 `/data/adb/tricky_store/`：
   - `keybox.xml`
   - `security_patch.txt`（可选，例如 `all=2026-11-01`）
   - `boot_key.bin` / `boot_hash.bin`（可选，`boot_hash` 缺省读 `ro.boot.vbmeta.digest`）
5. 重启。

---

## 5. 目录结构

```text
.
├── 01_host_vtee/
│   ├── vtee_hostd.c            # Host-OS AF_UNIX 守护进程（SO_PEERCRED + PR_SET_DUMPABLE=0）
│   ├── vtee_proto.h            # 二进制 RPC 协议 v8 与抽象 AF_UNIX 封装
│   ├── libvtee_hal_shim.c      # 厂商 HAL Binder 拦截库
│   ├── km_parcel.h             # AIDL IKeyMintDevice Parcel 编解码与 SPKI 提取
│   ├── rkpvb2_der.h            # RKP cert[1] DER/CBOR 修补
│   ├── vtee_elfpatch.c         # C 写成的 ARM64 ELF64 补丁工具（支持 inplace / RELRO / LOAD[1] 回退）
│   ├── vtee_client.c           # AF_UNIX ping / attest / shutdown 工具
│   ├── vtee_provision.c        # 下发配置、keybox、RoT、白名单与补丁名单
│   ├── vtee_kbinfo.c           # 解析 keybox 与 RKP 元数据（JSON）
│   ├── test_shim_dlopen.c      # linker64 dlopen 测试工具
│   └── build.sh                # 编译并清理构建机 RUNPATH
├── 02_rkpvb2_lkm/              # 可选内核模块源码（未打入发行版包）
├── 03_rkp_signer/              # 可选高通 RKP 自签、vtee_ctl.sh、自动续签脚本
├── 04_webui_src/               # React + TypeScript + Tailwind WebUI 源码
├── 05_ksu_module/              # META-INF、customize.sh、sepolicy.rule、启动脚本、webroot/
├── build_all.sh                # 编译并打包模块 zip
└── BUILD_FROM_SCRATCH.md       # 构建说明
```

---

## 6. 自己编译

```bash
# 需要 ARM64 clang/lld、OpenSSL 3（libcrypto.so.3）、python3、zip（编前端另需 node/npm）
bash build_all.sh
```

成品输出在 `dist/vtee_host_v1.0_arm64_module.zip`。

---

## 7. 常用命令与排错

```bash
CTL=/data/adb/modules/vtee_host/bin/vtee_ctl.sh

$CTL status                                           # 查看状态 JSON
/data/adb/modules/vtee_host/bin/vtee_client ping      # 测守护进程连通
/data/adb/modules/vtee_host/bin/vtee_client attest tee
$CTL reprovision                                      # 改完 /data/adb/tricky_store/* 后热重载
$CTL set-allowlist pkg1,pkg2                          # 按应用白名单（ALL 表示全部）
$CTL set-hide-sb 1                                    # 隐藏 StrongBox
$CTL set-rkp-pass 0                                   # 拦截/放行 RKP getHardwareInfo
$CTL rkp-sign                                         # 仅高通：自签 RKP keybox.xml
$CTL set-auto-renew 1 2                               # 剩余 <= 2 天自动续签
```

- **日志**：`/data/adb/vtee_host/boot.log`、`/data/adb/vtee_host/daemon.log`、`logcat -d -s vtee_hal_shim`。
- **检查是否挂上 HAL**：
  ```bash
  for p in /proc/[0-9]*; do
    grep -q libvtee_hal_shim "$p/maps" 2>/dev/null && echo "${p##*/}: $(tr '\0' ' ' < "$p/cmdline")"
  done
  ```
- **少见机型遇到 SELinux 拒绝**：看 `dmesg | grep -i avc | grep -iE 'keymint|strongbox|unix_stream_socket'`，把报错的源域加到 `/data/adb/modules/vtee_host/sepolicy.rule` 后重启。
- **恢复**：在 Root 管理器禁用或卸载 `vtee_host` 重启即可，不会永久改动 `/vendor` 分区。

---

## 开源协议

本项目采用 [Mozilla Public License 2.0 (MPL-2.0)](LICENSE)（详见 [NOTICE](NOTICE)），允许二改与分发：对原有文件的修改在分发时需按 MPL-2.0 公开并保留源仓库出处链接，独立新增文件不受传染。`02_rkpvb2_lkm/` 下的可选内核模块源码遵循 GPL。

## 联系方式

- 邮箱：[quadada819919@gmail.com](mailto:quadada819919@gmail.com)
