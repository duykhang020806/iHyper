<p align="center">
  <img src="assets/ihyper-logo.svg" alt="iHyper" width="96" height="96">
</p>

<h1 align="center">iHyper</h1>

<p align="center">
  Independent performance-focused fork of <a href="https://github.com/tiann/iDroid">tiann/iDroid</a> (based on <code>v0.6</code>), tuned for <strong>Snapdragon 8s Gen 4 / Adreno 825</strong> (Redmi Turbo 4 Pro) &amp; <strong>HyperOS</strong>.<br>
  Preserves full iOS Liquid Glass visuals and installs side-by-side with official iDroid under package ID <code>dev.ihyper.panel</code>.
</p>

<p align="center">
  <a href="https://github.com/duykhang020806/iHyper/releases/latest">Download APK</a> ·
  <a href="BENCHMARKS.md">Benchmarks</a> ·
  <a href="CHANGELOG.md">Changelog</a> ·
  <a href="TASKS.md">Task Tracker</a> ·
  <a href="UPSTREAM.md">Upstream Sync</a>
</p>

---

**iHyper** runs an unmodified Apple iOS 27.2.1 (`iPhone14,7`) userland natively on `arm64` Android inside a standard app — no root, no bootloader unlock, and no ROM flashing — using **`ikernel`** (`seccomp`-based XNU personality) and Metal-to-Vulkan hardware acceleration (`reims-vgpu` + `metal2vulkan`).

Unlike stripped-down forks that disable blur or transparency effects, iHyper keeps **full Liquid Glass rendering intact** and eliminates bottlenecks across Adreno tile memory, HyperOS thread scheduling, ADPF frame hints, and synchronous GPU memory release.

> **Disclaimer & Firmware Notice:** Expect rough edges and ongoing development. iHyper contains no Apple binaries or firmware — during setup, the app downloads iOS 27.2.1 directly from Apple's servers onto your device (or imports a local IPSW).

---

## Key Optimizations over Upstream `iDroid v0.6`

- **Adreno 825 Memoryless & Blend Pipeline (`T-011`, `T-012`, `T-014`):**
  - `metal2vulkan` patch `0038`: converts Memoryless render targets to `VK_IMAGE_USAGE_TRANSIENT_ATTACHMENT_BIT` + `LAZILY_ALLOCATED` memory to keep intermediate surfaces on Adreno tile GMEM.
  - `metal2vulkan` patch `0039`: enables raster-order `BGRA10_XR` multi-attachment support so GPU RenderBox (`RB_DISABLE_GPU=0`), compute blur (`CA_DISABLE_COMPUTE_BLUR=0`), and backdrop compute (`CA_DISABLE_BACKDROP_COMPUTE=0`) run at full quality, while isolating `WidgetRenderer*` (`RB_DISABLE_GPU=1`) to prevent gradient dual-source blend refusals in Today View / News widgets.
- **HyperOS 120 Hz Display Pacing (`T-010`):**
  - Sets `ASurfaceTransaction_setFrameRateWithChangeStrategy` (`FIXED_SOURCE` `>=90 Hz`) in `app/jni/display.c` for consistent 120 Hz surface cadence without dropped DisplayOut frames (`0 dropped / 0 waits`).
- **Thread `comm` Split, Tiered 5-Slot ADPF & P-Core Placement (`T-020`):**
  - `reims-vgpu` patch `0021`: splits Linux 15-byte truncated thread names (`reims-vgpu.grap`) into explicit frame threads (`rng`, `q-`, `ctrl`, `rfsh`) vs background shader compilation workers (`cmp-`).
  - `gpu/host/frame_hint.hpp`: prioritizes critical frame/present threads across 3 tiers (`[m2v-submit, m2v-complete, reims-vgpu.wind]` → `q-`/`rng` → `rt-h`/`ctrl`/`rfsh`/`ImageReader-`/`gpuh-`) inside HyperOS's 5-thread ADPF ceiling, keeping `m2v-blocks` and background compiles out.
  - `gpu-host` & `ikernel` (`kernel/proc.cpp`): schedules active GPU/decoder/IPC threads (`nice -8`) and `backboardd`/`SpringBoard` (`nice -6`) + foreground `.app/` processes (`nice -3`) onto performance cores (`CPUs 2..7`), while demoting `.appex/`, `WidgetRenderer*`, and indexers (`nice +4`).
- **Async GPU Block Release (`T-021`):**
  - Offloads `kRgfxAccelMethodFree` (`RGFX_CMD_BLOCK_RELEASE` + `munmap`) in `gpu/host/gpu-host.cpp` to a background `rel-worker` thread (`nice 0`), eliminating **`139–527 ms`** synchronous IPC freezes on `backboardd` (cut to `<= 0.4 ms` max burst in live 60s traces).
- **Network & Display Compatibility Ports (`T-018`):**
  - Integrates `COPY_INTERFACE` `IFXNAMSIZ=24` struct alignment fix, global IPv4/IPv6 UDP:443 `ENETUNREACH` QUIC fallback + `CFNetworkHTTP3Override=2`, and `panel_artwork()` status-bar scaling compatibility (inspired by `castorifet/SukiDroid`).
- **Full Side-by-Side Coexistence (`T-006`–`T-009`):**
  - Runs as `dev.ihyper.panel` with isolated abstract Unix sockets (`@ihyper-display`, `@dev.ihyper.panel.gpu`), custom sapphire prism icon/boot animation, and persistent release signing (`ANDROID_KEYSTORE`) so OTA/ADB upgrades (`adb install -r`) preserve existing iOS firmware and user data.

---

## Measured Performance (Redmi Turbo 4 Pro · Adreno 825)

Tested on **Xiaomi Redmi Turbo 4 Pro** (`20485178`, Snapdragon 8s Gen 4 / SM8735, Adreno 825, HyperOS, iOS 27.2.1):

### Controlled ADB Microbenchmarks (`v0.6` Baseline vs `iHyper`)

| Scenario | Upstream `iDroid v0.6` | `iHyper` (`v0.6.0.2+`) | Notes |
| --- | --- | --- | --- |
| **Control Center (Liquid Glass)** | `40.8 FPS` (med `24.98 ms`) | **`107.7 FPS`** (med `8.33 ms`, `p95 16.65 ms`) | `0/52` frames `>16.8 ms` |
| **Home Screen Swipe** | `~60 FPS` choppy w/ drops | **`95.6 FPS`** (med `8.33 ms`, `p95 16.65 ms`) | `1/125` frames `>16.8 ms` |
| **Settings Open / Close** | `18.2 FPS` (med `54.12 ms`, `p95 183.16 ms`) | **`45.0 FPS`** (`58.4 FPS` active, med `8.33 ms`) | Major launch/transition speedup |

### Real-Finger 60-Second Interactive Capture (`SurfaceFlinger` + `gpu-host --trace`)

Swiping Home / Today View / App Library, opening/closing apps, and dragging Control Center for 60s continuously:

| Metric | Pre-Async Free (`0ca7f29`) | Post-Async Free (`b545dbb`) | Change |
| --- | --- | --- | --- |
| **Effective FPS (`<=80 ms` active)** | `61.0 FPS` (`2209` frames) | **`64.9 FPS`** (`2820` frames) | `+3.9 FPS` sustained |
| **Median / P95 frame time** | `8.33 ms` / `41.63 ms` | **`8.33 ms` / `33.30 ms`** | **`-20%`** P95 latency |
| **Jank `>33.5 ms` / Stalls `>50 ms`** | `6.4%` (`142`) / `74` | **`4.6%` (`130`) / `45`** | **`-39%`** freezes `>50 ms` |
| **`kRgfxAccelMethodFree` (`4/0x102`)** | Up to **`527.3 ms`** / burst | **`0.4 ms`** max burst (`3.5 ms` / 149 calls) | **IPC freeze eliminated** |
| **DisplayOut dropped / waits** | `0 / 0` | **`0 / 0`** | Clean 120 Hz presentation |

Full logs and methodology are tracked in [BENCHMARKS.md](BENCHMARKS.md).

---

## Requirements

| Requirement | Details |
| --- | --- |
| **Processor** | `arm64` with LSE atomics (optimized for Snapdragon 8s Gen 4) |
| **Kernel** | Linux 5.13 or later (5.10 on some devices) |
| **Memory** | 8 GB+ RAM (12 GB+ recommended) |
| **Free storage** | ~40–50 GB free (less when using a local `.ipsw`) |
| **GPU** | Vulkan 1.x capable GPU (tuned for Qualcomm Adreno 825; Turnip & CPU fallback available) |
| **Firmware** | Apple iOS 27.2.1 (`iPhone14,7`), downloaded during in-app setup from Apple's servers |

---

## Getting Started

1. Download the latest `iHyper-*.apk` from [Releases](https://github.com/duykhang020806/iHyper/releases/latest) and install it alongside (or independently of) official `iDroid`.
2. Complete the in-app setup wizard:
   - **Check device:** verifies CPU, kernel, RAM, storage, and Vulkan GPU support.
   - **Allow processes:** disable Android/HyperOS Phantom Process restrictions & enable background battery unrestricted mode so guest processes aren't killed.
   - **Get firmware:** download iOS 27.2.1 (~11 GB, resumable) or import a local `.ipsw`.
   - **Prepare & Boot:** unpacks rootfs (~2 minutes), then boots iOS to the Home Screen.
3. **Upgrading without losing data:** subsequent releases signed with the repository's persistent keystore upgrade in-place via APK update or `adb install -r iHyper-*.apk`.

### Troubleshooting & Bug Reports

- Consult [KNOWN-ISSUES.md](KNOWN-ISSUES.md) and [KNOWN_BUGS.md](KNOWN_BUGS.md).
- To export logs: long-press the **iHyper** icon → **Settings** → **Share logs** before rebooting (each boot overwrites prior logs) and open an issue in this repository.

---

## Documentation & Multi-Agent Project State

| Document | Contents |
| --- | --- |
| [BENCHMARKS.md](BENCHMARKS.md) | Baseline & per-optimization FPS, frame latency, shader & IPC traces |
| [CHANGELOG.md](CHANGELOG.md) | Chronological fork changelog (`v0.6.0.1` → `v0.6.2`) |
| [TASKS.md](TASKS.md) & [PLAN.md](PLAN.md) | Optimization backlog, task IDs (`T-001`..`T-021`), and roadmap |
| [HANDOFF.md](HANDOFF.md) & [AGENTS.md](AGENTS.md) | Shared Codex / Antigravity workflow, startup read order, and handoff state |
| [DECISIONS.md](DECISIONS.md) & [DEVICE.md](DEVICE.md) | Architecture decisions & Redmi Turbo 4 Pro device profile |
| [UPSTREAM.md](UPSTREAM.md) | Safe rebase/merge workflow from `tiann/iDroid` into `ihyper` |
| [docs/architecture.md](docs/architecture.md) & [gpu/README.md](gpu/README.md) | Upstream system internals, Metal-to-Vulkan design, and build docs |
| [docs/building.md](docs/building.md) & [docs/development.md](docs/development.md) | Building `ikernel`, `gpu-host`, `fwprep`, and running tests |

---

## Legal & Trademarks

iHyper is an independent fork of [tiann/iDroid](https://github.com/tiann/iDroid) and is not affiliated with or endorsed by iDroid, Apple Inc., or Google LLC. iOS and iPhone are trademarks of Apple Inc.; Android is a trademark of Google LLC.

In compliance with [TRADEMARKS.md](TRADEMARKS.md) and GPL v3 section 7(e), this fork uses its own distinct application name (**iHyper**), Android package ID (`dev.ihyper.panel`), and original geometric prism logo/boot animation ([assets/ihyper-logo.svg](assets/ihyper-logo.svg), `tools/gen_logo.py`, `app/src/dev/ihyper/panel/BootAnimation.java`).

This repository contains no Apple firmware or proprietary Apple code. `kernel/gen/` contains syscall/MIG names derived from open-source XNU tables, and `gpu/bundle/compat/` provides compatibility definitions for linking against guest IOGPU frameworks at runtime.

## License

Copyright (C) 2026 the iDroid & iHyper contributors (see git history).

Licensed under the **GNU General Public License v3.0 or later** ([LICENSE](LICENSE)). Each source file declares its `SPDX-License-Identifier`:
- `gpu/patches/` and `gpu/bundle/compat/` follow `reims-vgpu` / `metal2vulkan` licensing (`GPL-2.0-or-later OR LGPL-3.0-or-later`).
- `tools/fwprep/aea/` is licensed under MIT ([tools/fwprep/aea/LICENSE](tools/fwprep/aea/LICENSE)).
- Contributions require DCO sign-off (`git commit -s`); see [CONTRIBUTING.md](CONTRIBUTING.md).
