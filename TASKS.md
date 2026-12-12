# TASKS.md — Task Tracker

**Legend:** `TODO` | `IN_PROGRESS` | `BLOCKED` | `DONE` | `DROPPED`
Every task MUST have an owner agent (`Antigravity` / `Codex` / `User`) and be updated immediately upon completion as part of the checkpoint protocol.

---

## Phase 0 — Shared State, Git Workflow & GitHub Fork
| ID | Task | Status | Owner | Notes / Output |
| --- | --- | --- | --- | --- |
| `T-001` | Rename `origin` → `upstream`, lock `upstream` push (`no_push`), create `upstream-main` & `ihyper` branches | `DONE` | Antigravity | Base `78d374c729b7c8e1edf428f74a42c13d044c09e4` (`v0.5-33-g78d374c`) |
| `T-002` | Create Persistent Shared Project State files (`AGENTS.md`, `GOALS.md`, `PLAN.md`, `TASKS.md`, `HANDOFF.md`, `DECISIONS.md`, `DEVICE.md`, `BENCHMARKS.md`, `UPSTREAM.md`, `KNOWN_BUGS.md`, `CHANGELOG.md`) and commit checkpoint | `DONE` | Antigravity | Committed on `ihyper` branch |
| `T-003` | Create GitHub fork `iHyper` from `tiann/iDroid`, configure `origin` remote, and push `ihyper` + `upstream-main` | `DONE` | User + Antigravity | Remote `origin` set to `https://github.com/duykhang020806/iHyper.git`; pushed `ihyper` and `upstream-main` |

## Phase 1 — Live ADB Device Audit & Baseline
| ID | Task | Status | Owner | Notes / Output |
| --- | --- | --- | --- | --- |
| `T-004` | Connect Redmi Turbo 4 Pro over ADB & verify live device hardware, HyperOS build, kernel, Vulkan driver, storage, and existing iDroid state (read-only) | `DONE` | Antigravity | Verified `20485178` (`onyx`, Android 17, `OS4.0.4.0.XOLCNXM`, Adreno 825, `v0.6` installed, `58G` free); updated `DEVICE.md` & `KNOWN_BUGS.md` |
| `T-005` | Capture reproducible baseline benchmarks on `v0.6` (boot time, Home swipe, open/close tabs/apps, Liquid Glass Control Center, Status Bar) into `BENCHMARKS.md` | `DONE` | Antigravity | Baseline + `no_hint`/`ca_blur`/`rb_gpu`/`all_gpu` A/B runs recorded (`BENCHMARKS.md`); original args restored cleanly |

## Phase 2 — Independent `iHyper` Rebrand, Packaging & CI Build
| ID | Task | Status | Owner | Notes / Output |
| --- | --- | --- | --- | --- |
| `T-006` | Decide final package ID (`dev.ihyper.panel`), signing strategy, and CI workflow (`.github/workflows/apk.yml`) | `DONE` | Antigravity | Logged in `DECISIONS.md` (`DEC-006`, `DEC-008`); isolated display socket `@ihyper-display` & GPU socket `@dev.ihyper.panel.gpu` |
| `T-007` | Implement package rename (`AndroidManifest.xml`, `app/src/**`, `app/jni/display.c`, `shortcuts.xml`, authorities/sockets/actions) | `DONE` | Antigravity | Moved to `dev.ihyper.panel`; host Java tests (`TorchLinkTest`, `InstallJobsTest`, `BootStatsTest`, `ExitSummaryTest`, `PhoneDisplayTest`) pass locally |
| `T-008` | Replace app label (`iHyper`), launcher icon, and boot picture/animation (`tools/gen_logo.py`, `app/res/`, `BootAnimation.java`) per `TRADEMARKS.md` | `DONE` | Antigravity | Custom sapphire/cyan/indigo prism monogram, `#080D1A`/`#38BDF8` palette, `assets/ihyper-logo.svg`, zero robot/apple assets |
| `T-009` | Verify full APK build (GitHub Actions `ubuntu-24.04` pipeline + release) & install side-by-side with `dev.idroid.panel` via ADB | `IN_PROGRESS` | Antigravity | CI workflow updated; triggering push + GitHub Release + ADB side-by-side verify next |

## Phase 3 — Targeted Performance Optimizations (Adreno 825 & HyperOS)
| ID | Task | Status | Owner | Notes / Output |
| --- | --- | --- | --- | --- |
| `T-010` | Implement & ADB-verify HyperOS 120 Hz frame-rate strategy (`ASurfaceTransaction_setFrameRateWithChangeStrategy` + `PanelView` surface pacing) | `IN_PROGRESS` | Antigravity | Implemented `FIXED_SOURCE` >=90 Hz in `app/jni/display.c`; pending CI APK & live ADB verification |
| `T-011` | Implement & ADB-verify `VK_IMAGE_USAGE_TRANSIENT_ATTACHMENT_BIT` (`LAZILY_ALLOCATED`) for Memoryless attachments in `gpu/patches/metal2vulkan` | `IN_PROGRESS` | Antigravity | Patch `0038` committed + Cargo tests (`pass`/`render_pass`/`floor`) passed; pending live ADB verification |
| `T-012` | Test enabling SwiftUI RenderBox GPU (`RB_DISABLE_GPU` toggle/removal) on Adreno 825 and verify stability + Status Bar/UI smoothness | `IN_PROGRESS` | Antigravity | Patch `0039` (`BGRA10_XR` raster-order blend) + `Gpu.highPerfAdreno` + `--guest-env-for` committed; pending live ADB check |
| `T-013` | Profile tab/app open-close stalls (`gpu-host --trace`, `ikernel --log frames`, `#671` completion waits) and optimize compile/cache/surface-RAM defaults | `IN_PROGRESS` | Antigravity | ADPF `frame_hint.hpp` filtering (`<=12` non-compile threads, 80% target, 3x spike clamp) + auto `--surface-ram 2048` committed; pending ADB bench |
| `T-014` | Evaluate compute blur / backdrop compute / render-pass blur trade-offs on Adreno 825 | `IN_PROGRESS` | Antigravity | Defaulted compute blur/backdrop ON for `highPerfAdreno` in `Gpu.java`; pending end-to-end iHyper APK benchmark |
| `T-015` | Verify host page-size safety (`sysconf(_SC_PAGESIZE)`) & audio/haptic/network regressions on device | `TODO` | Antigravity / Codex | Confirm no regressions |

## Phase 4 — Upstream `v0.6` Sync
| ID | Task | Status | Owner | Notes / Output |
| --- | --- | --- | --- | --- |
| `T-016` | Sync with `tiann/iDroid` `v0.6` (`bb5e85dd`) using `sync/v0.6` branch workflow (`UPSTREAM.md`) | `DONE` | Antigravity | Merged cleanly into `ihyper`; `upstream-main` & `main` fast-forwarded to `v0.6` |
| `T-017` | Sync with future `tiann/iDroid` updates (`v0.6+` / `v0.7`) using `sync/*` branch workflow | `TODO` | Antigravity / Codex | Watch `upstream/main` |
