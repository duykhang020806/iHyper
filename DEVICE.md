# DEVICE.md — Target Device Profile & Live Audit

**Target Hardware:** Redmi Turbo 4 Pro (`HyperOS China ROM`)
**Verification Status:** `VERIFIED` via live ADB (`20485178`) on 2026-12-12 20:30 (+07:00).

> **Rule for Agents:** Update live values only after observing `adb shell` output on the connected device, and never delete existing iOS firmware, IPSW, or Data volumes.

---

## 1. Verified Hardware & OS Specifications (`T-004`)
| Property | Live ADB Verified (`2026-12-12`) | Source Command |
| --- | --- | --- |
| **ADB Serial / Product** | `20485178` / `product:onyx` / `device:onyx` | `adb devices -l` |
| **Model ID** | `25053RT47C` (`ro.product.model` / `ro.product.device=onyx`) | `getprop` |
| **Android / SDK** | Android `17` (SDK `37`) | `getprop ro.build.version.release/sdk` |
| **ROM / Build** | HyperOS `OS4.0` (`OS4.0.4.0.XOLCNXM`, build `CP2A.260605.016`) | `getprop`, `files/gpu-driver` |
| **Linux Kernel** | `6.6.118-android15-8-g0908354dac1b-ab16143355-4k` (`aarch64`) | `uname -a` |
| **Host Page Size** | `4096` bytes | `getconf PAGESIZE` |
| **GPU & Driver** | Qualcomm `Adreno (TM) 825`, `OpenGL ES 3.2 V@0800.75.1` (`system` Vulkan driver active; `gpu-host` features `0x35a8b7bb9fffba87 ext 0x2d`) | `dumpsys SurfaceFlinger`, `files/gpu-host.log` |
| **Display & Refresh Rates** | `1280 × 2772`, `520 dpi`, modes: `120.0 / 90.0 / 60.0 Hz`, `peak_refresh_rate=120` | `dumpsys display`, `settings get system` |
| **Storage (`/data/user/0`)** | `232G` total, `174G` used, **`58G` avail (`75%` used)** | `df -h /data` |
| **Phantom Process Limit** | `2147483647` (already lifted) | `device_config get activity_manager max_phantom_processes` |
| **Idle Thermal Baseline** | `38.5°C – 41.4°C` across thermal zones | `/sys/class/thermal/thermal_zone*/temp` |

---

## 2. Live Official iDroid Installation State on Device (`T-004`)
| Item | Observed State (`2026-12-12 20:30`) |
| --- | --- |
| **Installed Package** | `dev.idroid.panel` — `versionName=0.6`, `versionCode=310`, `lastUpdateTime=2026-12-12 20:20:40` |
| **Data Directory** | `/data/user/0/dev.idroid.panel` |
| **`files/gpu-host.args`** | `--surface-ram` `2048` |
| **`files/ikernel.args`** | `--refresh` `120` |
| **`files/gpu-driver`** | `system` (`1797081640955 Redmi/onyx/onyx:17/CP2A.260605.016/OS4.0.4.0.XOLCNXM:user/release-keys`) |
| **Camera ISP** | Present (`files/camera-provider`, `files/camera-capabilities.json`) -> `cameracaptured` runs on GPU in `v0.6` |
| **Live `gpu-host.log` Findings** | `surfaces: in place, cached (surface RAM 2048 MiB, linear textures' rows aligned to 64 bytes)`. ADPF frame hint (`75–91 threads`) reported **median 20.5–39.6 ms** swap-to-picture (**longest 117.6–137.6 ms**) vs **6.25 ms** target; `no copy of surface 1/2's present after 50 ms`; `cameracaptured` refused compute pipeline `rwppCornerResponseShort` |
| **Live `ikernel.log` Findings** | `YouTube` `WidgetKitExtension.appex` crash-looping (`signal 4 code 1` illegal instruction); `PassbookWidgetsExtension-iPhone`, `ScreenTimeWidgetExtension`, `MercuryPosterExtension` terminated with `host signal 9` |

---

## 3. Device-Specific Constraints & Guardrails
- **CRITICAL STORAGE CONSTRAINT (`58G` free):** Official `dev.idroid.panel` already uses a full iOS rootfs/Data volume inside the `174G` used on `/data`. Installing `iHyper` as a separate package with its own ~40–50 GB firmware/rootfs will leave `< 15 GB` free unless space is freed first or a lighter/shared setup is agreed with the user.
- **Refresh Rate & ADPF:** `v0.6` (`frame_hint.hpp`) tracks `75–91` threads in `libgpuhost.so` against a `6.25 ms` target (`120 Hz * 3/4`), yet median frame swap-to-picture is `20.5–39.6 ms`. Must profile where those `20–40 ms` are spent (Vulkan submission, Adreno GPU execution, RenderBox CPU, or `DisplayLink`/SurfaceFlinger sync).
