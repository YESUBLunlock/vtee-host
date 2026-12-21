# vtee-host (универсальная Host-OS версия)

[English](README.md) | [简体中文](README_ZH.md) | **Русский**

> **Предупреждение**
> Данный проект и предварительно собранный релизный модуль предоставляются **«как есть»**, без каких-либо гарантий корректной работы на вашем устройстве, ядре или прошивке. Реализации KeyMint HAL, структура ELF-библиотек vendor, политики SELinux и StrongBox различаются у разных производителей. Полный исходный код доступен в этом репозитории — вы можете самостоятельно изучить, адаптировать и пересобрать модуль под своё устройство.

---

## 1. Обзор

`vtee-host` — это **универсальный Host-OS форк** проекта `gunyah-vtee`. Он полностью избавляется от зависимости от AVF / Gunyah EL2 ВМ (`crosvm` + `microdroid_kernel` + `AF_VSOCK`) и запускает службу подписи аттестации Virtual TEE как лёгкий нативный демон (`vtee_hostd`) непосредственно в основной ОС через абстрактный сокет Linux `AF_UNIX` (`@km_ipc_svc`).

Ключевые отличия от EL2-версии:
- **Широкая совместимость устройств**: не требуются `/dev/gunyah`, `/dev/kvm`, `/dev/vhost-vsock`, `crosvm` и AVF — подходит для устройств **ARM64 Android 12–16** с AIDL KeyMint HAL (Qualcomm, MediaTek, Exynos, Tensor, Unisoc).
- **Без `ptrace`, без Zygisk, без инъекции в `keystore2`**: сохранён механизм перехвата внутри процессов Vendor KeyMint / RKP / Soter HAL через `libvtee_hal_shim.so` (без зависимости от `libcrypto`).
- **Динамический ELF64-патчер на чистом C (`vtee_elfpatch`)**: во время установки модуля (`customize.sh`) автоматически патчит оригинальные системные библиотеки `/vendor/lib64/android.hardware.security.keymint-V*-ndk.so` (V1–V4), `rkp-V*-ndk.so` и опционально `soter-V*-ndk.so` прямо на устройстве, без Python и компилятора.
- **Защита IPC в Host-OS**:
  - Используется абстрактный сокет `AF_UNIX` (`@km_ipc_svc`) — никаких файлов сокета в файловой системе.
  - Проверка `SO_PEERCRED` на каждое подключение: сторонние и изолированные приложения (`uid >= 10000`) немедленно отклоняются; системным и vendor HAL UID (`uid < 10000`, включая `system` `1000`, `keystore` `1017` и OEM StrongBox UID вроде `2910`) разрешены операции подписи; административные команды (конфигурация, загрузка keybox, остановка) строго ограничены `uid == 0`.
  - Включены `PR_SET_DUMPABLE=0` и `umask(0077)` для защиты ключей CA в памяти.
- **Низкая задержка и малый расход памяти**: измеренный RTT `ping` составляет ~`0.08ms` (против ~`3.2ms` через Gunyah VSOCK), потребление ОЗУ ~`8MB RSS` (вместо 128MB ВМ + `crosvm`).
- **Универсальный установщик**: поддержка **KernelSU**, **KernelSU Next** (включая `meta-nomount`), **Magisk** и **APatch**, встроенный WebUI на React 19 + Tailwind CSS v4.

---

## 2. Архитектура

```text
Приложение / Android Framework
   │  Binder IPC
   ▼
keystore2 (не изменяется и не инъектируется)
   │  AIDL IKeyMintDevice (стабильный ABI V1–V4) / IRemotelyProvisionedComponent
   ▼
Процесс Vendor HAL (KeyMint / StrongBox / Soter от Qualcomm / MediaTek / Samsung / Pixel)
   ├─ Динамически пропатченная *-V*-ndk.so (через vtee_elfpatch в customize.sh)
   ├─ libvtee_hal_shim.so (только libbinder_ndk + liblog + libc + libdl)
   │     ├─ Удаляет challenge -> реальный TEE генерирует ключи и SPKI
   │     └─ Подключается к абстрактному AF_UNIX-сокету @km_ipc_svc
   ▼
vtee_hostd (root-демон, PR_SET_DUMPABLE=0, ~8MB RSS)
   ├─ Фильтр SO_PEERCRED: uid >= 10000 отклоняется; админ-операции только uid == 0
   ├─ OpenSSL 3 (встроенный libcrypto.so.3 через $ORIGIN/../lib64, без внешних зависимостей)
   ├─ Подпись листа X.509 Key Attestation (OID 1.3.6.1.4.1.11129.2.1.17)
   ├─ Формирование RootOfTrust (verifiedBootKey, deviceLocked=TRUE, VERIFIED)
   ├─ Поддержка StrongBox SubCA, VTAK, Soter и белого списка приложений
   └─ Возврат цепочки сертификатов в HAL shim
```

### Сравнение с EL2-версией (`gunyah-vtee`)
| Параметр | `gunyah-vtee` (EL2) | `vtee-host` (Host-OS) |
| :--- | :--- | :--- |
| Изоляция памяти ключей | Изолированные физические страницы EL2 ВМ | Память root-демона хоста (`PR_SET_DUMPABLE=0`, `SO_PEERCRED`) |
| Требуется гипервизор / AVF | Да (`/dev/gunyah` + `crosvm` + `microdroid_kernel`) | **Нет** |
| Патчинг библиотек vendor | Заранее под конкретную модель | **Динамически при установке через C-утилиту `vtee_elfpatch`** |
| Задержка / память | ~`3.2ms` / `128MB` ВМ | ~`0.08ms` / ~`8MB` RSS |
| Root-менеджеры | KernelSU | KernelSU / KernelSU Next / Magisk / APatch |

---

## 3. Совместимость и ограничения

- **Поддерживается**: устройства ARM64 (`aarch64`) с Android 12–16, использующие AIDL-библиотеку `android.hardware.security.keymint-V{1,2,3,4}-ndk.so`.
- **Не поддерживается**:
  - Устройства только с 32-битной архитектурой (`armeabi-v7a`).
  - Старые прошивки исключительно с HIDL Keymaster 3/4 без AIDL `keymint-V*-ndk.so`.
- **Автономный выпуск RKP через Qualcomm QTEE (`vtee_rkpsign` + `kmcli`)**: включается автоматически при наличии `/vendor/lib64/libkeymasterdeviceutils.so`; на не-Qualcomm платформах пропускается (используйте собственный `/data/adb/tricky_store/keybox.xml`).
- **Опциональный `rkpvb2.ko`**: исходники сохранены в `02_rkpvb2_lkm/` для справки, но не включены в универсальный релизный архив, так как требуют подгонки BTF-смещений и kCFI-хешей под конкретное ядро.

---

## 4. Установка (релизный модуль)

1. Скачайте `vtee_host_v1.0_arm64_module.zip` со страницы [Releases](https://github.com/YESUBLunlock/vtee-host/releases).
2. **Если ранее был установлен `gunyah_vtee`**: отключите или удалите `gunyah_vtee` и перезагрузите устройство перед установкой `vtee-host`, чтобы в `/vendor/lib64/` были видны оригинальные библиотеки (`customize.sh` безопасно прервёт установку с кодом `3`, если библиотека уже пропатчена).
3. Установите zip через **KernelSU / KernelSU Next / Magisk / APatch**.
   Во время установки `customize.sh` автоматически:
   - Сканирует `/proc/<pid>/maps` запущенных процессов `*keymint*` / `*strongbox*` / `*soter*` (с резервным поиском в `/vendor/lib64/`) для определения нужных `*-V*-ndk.so`.
   - Патчит оригинальные библиотеки через `vtee_elfpatch` (3 уровня размещения: `inplace_dynamic` -> `reloc_relro` с выравниванием `p_memsz` -> `reloc_load1`).
   - Считывает домены SELinux активных HAL из `/proc/<pid>/attr/current` и добавляет соответствующие правила `unix_stream_socket` в `sepolicy.rule`.
4. Поместите файлы ключей в `/data/adb/tricky_store/`:
   - `keybox.xml` (обязателен, если не используется самоподпись Qualcomm)
   - `security_patch.txt` (опционально, например `all=2026-11-01`)
   - `boot_key.bin` / `boot_hash.bin` (опционально; при отсутствии `boot_hash` используется `ro.boot.vbmeta.digest`)
5. Перезагрузите устройство.

---

## 5. Структура репозитория

```text
.
├── 01_host_vtee/
│   ├── vtee_hostd.c            # Host-OS демон AF_UNIX (SO_PEERCRED + PR_SET_DUMPABLE=0)
│   ├── vtee_proto.h            # Бинарный протокол RPC v8 и хелперы абстрактного AF_UNIX
│   ├── libvtee_hal_shim.c      # Перехватчик Binder для KeyMint / RKP / Soter без libcrypto
│   ├── km_parcel.h             # Кодек AIDL IKeyMintDevice и извлечение SPKI
│   ├── rkpvb2_der.h            # Патчер DER/CBOR для RKP cert[1]
│   ├── vtee_elfpatch.c         # Независимый ELF64-патчер на C (3 уровня размещения)
│   ├── vtee_client.c           # Утилита AF_UNIX (ping / attest / shutdown)
│   ├── vtee_provision.c        # Загрузка конфигурации, keybox, RoT и списков
│   ├── vtee_kbinfo.c           # Инспектор метаданных keybox и RKP (JSON)
│   ├── test_shim_dlopen.c      # Тест загрузки через Bionic linker64
│   └── build.sh                # Сборка бинарников и очистка хостовых RUNPATH
├── 02_rkpvb2_lkm/              # Исходники опционального LKM (не входят в универсальный zip)
├── 03_rkp_signer/
│   ├── vtee_rkpsign.c          # Опциональный выпуск RKP keybox.xml через Qualcomm QTEE
│   ├── kmcli.c                 # Клиент Qualcomm KeymasterUtils::send_cmd(0x3122)
│   ├── vtee_ctl.sh             # Бэкенд управления для WebUI и CLI
│   ├── vtee_autorenew_daemon.sh# Демон автопродления RKP (проверка 6ч / пауза 12ч)
│   └── build_rkpsign.sh
├── 04_webui_src/               # Исходники WebUI (React 19 + TypeScript + Tailwind CSS v4)
├── 05_ksu_module/              # META-INF (Magisk), customize.sh, sepolicy.rule, скрипты, webroot/
├── build_all.sh                # Полная сборка и упаковка универсального zip-модуля
└── BUILD_FROM_SCRATCH.md       # Краткая техническая справка по сборке
```

---

## 6. Сборка из исходников

```bash
# Требуются ARM64 clang/lld, OpenSSL 3 (libcrypto.so.3), python3, zip (для WebUI также node/npm)
bash build_all.sh
```

Готовый архив модуля: `dist/vtee_host_v1.0_arm64_module.zip`.
Все хостовые пути `RUNPATH` автоматически очищаются при сборке (`$ORIGIN/../lib64` остаётся только у бинарников, использующих `libcrypto.so.3`).

---

## 7. Управление через CLI

```bash
CTL=/data/adb/modules/vtee_host/bin/vtee_ctl.sh

# Полный JSON-статус демона, keybox, флагов и автопродления
$CTL status

# Прямая проверка демона и локальной подписи аттестации
/data/adb/modules/vtee_host/bin/vtee_client ping
/data/adb/modules/vtee_host/bin/vtee_client attest tee

# Горячая перезагрузка конфигурации после изменения /data/adb/tricky_store/*
$CTL reprovision

# Белый список приложений (пусто или ALL = все приложения)
$CTL set-allowlist com.google.android.gms,io.github.vvb2060.keyattestation

# Скрыть StrongBox / переключить пропуск RKP
$CTL set-hide-sb 1
$CTL set-rkp-pass 0

# Только Qualcomm: выпуск нового RKP keybox.xml и включение автопродления
$CTL rkp-sign
$CTL set-auto-renew 1 2
```

---

## 8. Диагностика и восстановление

- **Логи**:
  - Запуск модуля и перехват HAL: `/data/adb/vtee_host/boot.log`
  - Вывод демона: `/data/adb/vtee_host/daemon.log`
  - Лог shim в logcat: `logcat -d -s vtee_hal_shim`
- **Проверка процессов с загруженным `libvtee_hal_shim.so`**:
  ```bash
  for p in /proc/[0-9]*; do
    grep -q libvtee_hal_shim "$p/maps" 2>/dev/null && echo "${p##*/}: $(tr '\0' ' ' < "$p/cmdline")"
  done
  ```
- **Отказы SELinux на нестандартном OEM HAL**: проверьте `dmesg | grep -i avc | grep -iE 'keymint|strongbox|unix_stream_socket'`, добавьте указанный домен в `/data/adb/modules/vtee_host/sepolicy.rule` и перезагрузите устройство.
- **Полный откат**: отключите или удалите модуль `vtee_host` в root-менеджере и перезагрузитесь; раздел `/vendor` на диске остаётся нетронутым.
