# vtee-host (Host-OS версия)

[English](README.md) | [简体中文](README_ZH.md) | **Русский**

> [!IMPORTANT]
> **Нет гарантии, что это заработает на вашем устройстве или прошивке, но весь исходный код предоставлен — вы можете сами его изменить и пересобрать.**
> (Версии KeyMint HAL, структура vendor ELF, политики SELinux и StrongBox различаются на разных устройствах.)

---

## 1. Что это

`vtee-host` — это Host-OS ветка `gunyah-vtee`. Вместо запуска ВМ Gunyah EL2 (`crosvm` + `microdroid_kernel` + `AF_VSOCK`) служба подписи (`vtee_hostd`) работает как обычный root-демон в основной ОС и принимает запросы от vendor HAL через абстрактный сокет Linux `AF_UNIX` (`@km_ipc_svc`).

> **О названии**: префикс `vtee` сохранён для совместимости с протоколом и скриптами `gunyah-vtee`, но это **не** настоящий TEE и не виртуальная машина. В этой ветке нет ВМ или аппаратной изоляции: приватный ключ CA хранится в обычной памяти root-демона `vtee_hostd` с базовой защитой через `SO_PEERCRED` и `PR_SET_DUMPABLE=0`. Если нужна изоляция на уровне ВМ EL2, используйте [gunyah-vtee](https://github.com/YESUBLunlock/gunyah-vtee).

Основные отличия от EL2-ветки:
- **Без AVF / Gunyah / KVM / `crosvm`**: подходит для большего числа ARM64-устройств с Android 12–16 и AIDL KeyMint HAL (Qualcomm, MediaTek, Exynos, Tensor и др.).
- **Тот же перехват в HAL**: перехват по-прежнему происходит внутри процесса vendor KeyMint / RKP / Soter HAL через `libvtee_hal_shim.so` (без `ptrace`, без Zygisk, без правки `keystore2`, без `libcrypto` внутри shim).
- **Патч штатных библиотек при установке**: в модуль включена небольшая C-утилита `vtee_elfpatch` (зависимости только `libc` и `libdl`), поэтому `customize.sh` патчит оригинальные `/vendor/lib64/android.hardware.security.keymint-V*-ndk.so` (V1–V4), `rkp-V*-ndk.so` и опционально `soter-V*-ndk.so` прямо при прошивке модуля — Python и компилятор на телефоне не нужны.
- **Проверка прав по сокету**: абстрактный сокет `AF_UNIX` `@km_ipc_svc` (файла сокета на диске нет), проверка `SO_PEERCRED` на каждое подключение (`uid >= 10000` отклоняется, HAL UID `< 10000` вроде `1000`/`1017`/`2910` допускаются к подписи, настройка/загрузка/остановка — только `uid == 0`), включён `PR_SET_DUMPABLE=0`.
- **Меньше накладных расходов**: ~`0.08ms` на `ping` и ~`8MB` RSS (против ~`3.2ms` и ВМ на `128MB` в Gunyah-версии).
- **Установщик модуля**: работает в KernelSU, KernelSU Next (включая `meta-nomount`), Magisk и APatch, WebUI в комплекте.

---

## 2. Схема работы

```text
Приложение / Framework
   │  Binder
   ▼
keystore2 (без изменений)
   │  AIDL IKeyMintDevice (V1–V4) / IRemotelyProvisionedComponent
   ▼
Vendor HAL (KeyMint / StrongBox / Soter)
   ├─ Штатная *-V*-ndk.so, пропатченная vtee_elfpatch при установке
   ├─ libvtee_hal_shim.so (libbinder_ndk + liblog + libc + libdl)
   │     ├─ Убирает challenge -> штатный HAL создаёт ключи и SPKI
   │     └─ Подключается к абстрактному сокету AF_UNIX @km_ipc_svc
   ▼
vtee_hostd (root-демон, ~8MB RSS)
   ├─ Проверка SO_PEERCRED (отказ uid >= 10000; админ-команды только uid == 0)
   ├─ OpenSSL 3 (встроенный libcrypto.so.3 через $ORIGIN/../lib64)
   ├─ Подпись листа X.509 (OID 1.3.6.1.4.1.11129.2.1.17)
   ├─ Запись RootOfTrust (verifiedBootKey, deviceLocked=TRUE, VERIFIED)
   ├─ Опционально StrongBox SubCA, VTAK, Soter, allowlist
   └─ Возврат цепочки сертификатов в HAL shim
```

### Сравнение с `gunyah-vtee`
| Параметр | `gunyah-vtee` (EL2) | `vtee-host` (Host-OS) |
| :--- | :--- | :--- |
| Где хранится ключ CA | В памяти ВМ EL2 | В памяти root-демона хоста (`PR_SET_DUMPABLE=0`) |
| Нужен AVF / Gunyah / KVM | Да | Нет |
| Патчинг `.so` из `/vendor` | Заранее под конкретную прошивку | При установке через `vtee_elfpatch` |
| Замер `ping` / память | ~`3.2ms` / `128MB` ВМ | ~`0.08ms` / ~`8MB` RSS |
| Root-менеджеры | KernelSU | KernelSU / KernelSU Next / Magisk / APatch |

---

## 3. Совместимость и ограничения

- **Подходит для**: ARM64 (`aarch64`) Android 12–16 с AIDL `android.hardware.security.keymint-V{1,2,3,4}-ndk.so`.
- **Не подходит для**: 32-битных устройств и старых прошивок только с HIDL Keymaster 3/4 без AIDL KeyMint NDK.
- **Выпуск RKP на Qualcomm (`vtee_rkpsign` + `kmcli`)**: работает только при наличии `/vendor/lib64/libkeymasterdeviceutils.so`; на остальных SoC пропускается (нужен свой `keybox.xml` в `/data/adb/tricky_store/`).
- **Опциональный `rkpvb2.ko`**: исходники оставлены в `02_rkpvb2_lkm/` для справки и не входят в релизный zip, так как привязаны к BTF-смещениям и хешам kCFI конкретного ядра.

---

## 4. Установка

1. Скачайте `vtee_host_v1.0_arm64_module.zip` из [Releases](https://github.com/YESUBLunlock/vtee-host/releases).
2. Если раньше стоял `gunyah_vtee`, сначала отключите/удалите его и перезагрузитесь, чтобы восстановились оригинальные `/vendor/lib64/*.so` (при обнаружении уже пропатченного файла `customize.sh` завершится с кодом `3`).
3. Установите zip через KernelSU / KernelSU Next / Magisk / APatch.
   `customize.sh` проверит `/proc/<pid>/maps` запущенных процессов `*keymint*` / `*strongbox*` / `*soter*` (или `/vendor/lib64/`), пропатчит найденные `*-V*-ndk.so` с помощью `vtee_elfpatch` и добавит активные домены SELinux в `sepolicy.rule`.
4. Положите файлы в `/data/adb/tricky_store/`:
   - `keybox.xml`
   - `security_patch.txt` (опционально, например `all=2026-11-01`)
   - `boot_key.bin` / `boot_hash.bin` (опционально; без `boot_hash` берётся `ro.boot.vbmeta.digest`)
5. Перезагрузитесь.

---

## 5. Структура

```text
.
├── 01_host_vtee/
│   ├── vtee_hostd.c            # Host-OS демон AF_UNIX (SO_PEERCRED + PR_SET_DUMPABLE=0)
│   ├── vtee_proto.h            # Бинарный протокол RPC v8 и хелперы AF_UNIX
│   ├── libvtee_hal_shim.c      # Перехватчик Binder для vendor HAL
│   ├── km_parcel.h             # Разбор AIDL IKeyMintDevice и извлечение SPKI
│   ├── rkpvb2_der.h            # Патч DER/CBOR для RKP cert[1]
│   ├── vtee_elfpatch.c         # C-патчер ARM64 ELF64 (inplace / RELRO / LOAD[1])
│   ├── vtee_client.c           # Утилита ping / attest / shutdown
│   ├── vtee_provision.c        # Загрузка конфига, keybox, RoT и списков
│   ├── vtee_kbinfo.c           # Метаданные keybox и RKP в JSON
│   ├── test_shim_dlopen.c      # Тест загрузки через linker64
│   └── build.sh                # Сборка и очистка хостовых RUNPATH
├── 02_rkpvb2_lkm/              # Исходники опционального LKM (не в архиве релиза)
├── 03_rkp_signer/              # Опциональный выпуск RKP для Qualcomm, vtee_ctl.sh, автопродление
├── 04_webui_src/               # Исходники WebUI (React + TypeScript + Tailwind)
├── 05_ksu_module/              # META-INF, customize.sh, sepolicy.rule, скрипты, webroot/
├── build_all.sh                # Сборка и упаковка zip-модуля
└── BUILD_FROM_SCRATCH.md       # Заметки по сборке
```

---

## 6. Сборка из исходников

```bash
# Нужны ARM64 clang/lld, OpenSSL 3 (libcrypto.so.3), python3, zip (для WebUI ещё node/npm)
bash build_all.sh
```

Собранный архив: `dist/vtee_host_v1.0_arm64_module.zip`.

---

## 7. CLI и диагностика

```bash
CTL=/data/adb/modules/vtee_host/bin/vtee_ctl.sh

$CTL status                                           # Статус в JSON
/data/adb/modules/vtee_host/bin/vtee_client ping      # Проверка демона
/data/adb/modules/vtee_host/bin/vtee_client attest tee
$CTL reprovision                                      # Перечитать /data/adb/tricky_store/*
$CTL set-allowlist pkg1,pkg2                          # Список пакетов (ALL = все)
$CTL set-hide-sb 1                                    # Скрыть StrongBox
$CTL set-rkp-pass 0                                   # Блокировать/пропускать RKP getHardwareInfo
$CTL rkp-sign                                         # Только Qualcomm: выпуск RKP keybox.xml
$CTL set-auto-renew 1 2                               # Автопродление за <= 2 дня до конца
```

- **Логи**: `/data/adb/vtee_host/boot.log`, `/data/adb/vtee_host/daemon.log`, `logcat -d -s vtee_hal_shim`.
- **Проверить, где загружен shim**:
  ```bash
  for p in /proc/[0-9]*; do
    grep -q libvtee_hal_shim "$p/maps" 2>/dev/null && echo "${p##*/}: $(tr '\0' ' ' < "$p/cmdline")"
  done
  ```
- **Отказы SELinux на нестандартном HAL**: посмотрите `dmesg | grep -i avc | grep -iE 'keymint|strongbox|unix_stream_socket'`, допишите указанный домен в `/data/adb/modules/vtee_host/sepolicy.rule` и перезагрузитесь.
- **Откат**: отключите или удалите `vtee_host` в root-менеджере и перезагрузитесь; оригиналы в `/vendor` не изменяются.

---

## Лицензия

Проект распространяется под лицензией [Mozilla Public License 2.0 (MPL-2.0)](LICENSE) (см. [NOTICE](NOTICE)) — при распространении правки в исходных файлах должны публиковаться под MPL-2.0 с сохранением ссылки на исходный репозиторий (новые отдельные файлы не затрагиваются). Опциональный модуль ядра в `02_rkpvb2_lkm/` — GPL.

## Контакты

- Email: [quadada819919@gmail.com](mailto:quadada819919@gmail.com)
