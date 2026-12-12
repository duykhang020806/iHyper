# DEVICE.md — Target Device Profile & Live Audit

**Target Hardware:** Redmi Turbo 4 Pro (`HyperOS China ROM`)
**Verification Status:** `[PENDING ADB VERIFICATION]` — `adb devices -l` returned 0 attached devices on 2026-12-12 20:20 (+07:00).

> **Rule for Agents:** Do NOT overwrite `[PENDING ADB VERIFICATION]` values with assumptions. Update each field only after observing live `adb shell` output on the connected device, and never delete existing iOS firmware, IPSW, or Data volumes.

---

## 1. Known Hardware Specifications (Vendor Specs + Historical `deja:3d546550` Reference — Re-verify Live)
| Property | Expected / Historical Reference | Live ADB Verified (`T-004`) |
| --- | --- | --- |
| **Marketing Model** | Redmi Turbo 4 Pro | `[PENDING ADB]` |
| **Device Codename / Model ID** | `onyx` / `25053RT47C` (from `deja:3d546550`, re-verify) | `[PENDING ADB]` |
| **SoC** | Qualcomm Snapdragon 8s Gen 4 (`arm64`) | `[PENDING ADB]` |
| **CPU Topology** | 1× Cortex-X4 @ 3.21 GHz + 3× Cortex-A720 @ 3.01 GHz + 2× Cortex-A720 @ 2.80 GHz + 2× Cortex-A720 @ 2.02 GHz | `[PENDING ADB]` |
| **GPU** | Qualcomm Adreno 825 (1024 shading units) | `[PENDING ADB]` |
| **Vulkan Driver** | Qualcomm proprietary (`V@0800.75.1` historical, re-verify) | `[PENDING ADB]` |
| **RAM** | 12 GB physical (`~11.0 GiB` usable) | `[PENDING ADB]` |
| **Display & Refresh Rates** | `1280 × 2772`, `60 / 90 / 120 Hz` | `[PENDING ADB]` |
| **ROM / OS / Kernel** | HyperOS China ROM (`OS4.0` / Android `17` / Linux `6.6.118` historical, re-verify) | `[PENDING ADB]` |
| **Host Page Size** | `getconf PAGESIZE` (`4096` historical, re-verify) | `[PENDING ADB]` |

---

## 2. Live iDroid Installation State on Device (`T-004`)
| Item | Command to Check | Live State |
| --- | --- | --- |
| **ADB Serial** | `adb devices -l` | `[PENDING ADB]` |
| **Official Package Installed** | `adb shell dumpsys package dev.idroid.panel \| grep -E "versionName\|versionCode"` | `[PENDING ADB]` |
| **Free Internal Storage** | `adb shell df -h /data` | `[PENDING ADB]` |
| **Phantom Process Limit** | `adb shell device_config get activity_manager max_phantom_processes` | `[PENDING ADB]` |
| **App `files/gpu-host.args`** | `adb shell run-as dev.idroid.panel cat files/gpu-host.args` | `[PENDING ADB]` |
| **App `files/ikernel.args`** | `adb shell run-as dev.idroid.panel cat files/ikernel.args` | `[PENDING ADB]` |
| **GPU Probe / Driver Mode** | `adb shell run-as dev.idroid.panel cat files/gpu-driver` | `[PENDING ADB]` |
| **Recent `gpu-host.log` Summary** | `adb shell run-as dev.idroid.panel tail -n 30 files/gpu-host.log` | `[PENDING ADB]` |
| **HyperOS Refresh Rate Mode** | `adb shell settings get system peak_refresh_rate` / `user_refresh_rate` | `[PENDING ADB]` |

---

## 3. Device-Specific Notes & HyperOS Constraints
- **Refresh Rate Throttling (`gpu/README.md`):** HyperOS / MIUI caps display refresh to 60 Hz when idle without active touch or during night/power-saving modes unless SurfaceControl rate hints and ROM per-app 120 Hz settings are properly configured.
- **Thermal Throttling:** Combined CPU (`RB_DISABLE_GPU=1` RenderBox) + GPU (metal2vulkan imageblock emulation) load raises SoC temperature and lowers clocks quickly on sustained UI drags.
- **Storage Guardrail:** Official `dev.idroid.panel` firmware/Data lives under `/data/user/0/dev.idroid.panel/files/`. `iHyper` will use its own separate package directory; verify >= 50 GB free before installing a second full iOS rootfs, or document user-approved sharing/staging workflow.
