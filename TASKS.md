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
| `T-006` | Decide final package ID (`dev.ihyper.panel`), signing strategy, and CI workflow (`.github/workflows/apk.yml`) | `TODO` | Antigravity / Codex | Log in `DECISIONS.md` |
| `T-007` | Implement package rename (`AndroidManifest.xml`, `app/src/**`, `app/jni/display.c`, `shortcuts.xml`, authorities/sockets/actions) | `TODO` | Codex / Antigravity | Keep clean isolated commits |
| `T-008` | Replace app label (`iHyper`), launcher icon, and boot picture/animation (`tools/gen_logo.py`, `app/res/`, `BootAnimation.java`) per `TRADEMARKS.md` | `TODO` | Antigravity / Codex | Must contain no iDroid logo assets |
| `T-009` | Verify full APK build (GitHub Actions `xcode-27` or hybrid local build) & install side-by-side with `dev.idroid.panel` via ADB | `TODO` | Codex / Antigravity | Verify zero package/signature conflict |

## Phase 3 — Targeted Performance Optimizations (Adreno 825 & HyperOS)
| ID | Task | Status | Owner | Notes / Output |
| --- | --- | --- | --- | --- |
| `T-010` | Implement & ADB-verify HyperOS 120 Hz frame-rate strategy (`ASurfaceTransaction_setFrameRateWithChangeStrategy` + `PanelView` surface pacing) | `TODO` | Codex / Antigravity | Compare against baseline in `BENCHMARKS.md` |
| `T-011` | Implement & ADB-verify `VK_IMAGE_USAGE_TRANSIENT_ATTACHMENT_BIT` (`LAZILY_ALLOCATED`) for Memoryless attachments in `gpu/patches/metal2vulkan` | `TODO` | Antigravity / Codex | Check pixel correctness (`metalfetch`) + Liquid Glass FPS |
| `T-012` | Test enabling SwiftUI RenderBox GPU (`RB_DISABLE_GPU` toggle/removal) on Adreno 825 and verify stability + Status Bar/UI smoothness | `TODO` | Codex / Antigravity | Roll back or gate behind option if corruption occurs |
| `T-013` | Profile tab/app open-close stalls (`gpu-host --trace`, `ikernel --log frames`, `#671` completion waits) and optimize compile/cache/surface-RAM defaults | `TODO` | Antigravity / Codex | Record before/after P95 & frame-gap spikes |
| `T-014` | Evaluate compute blur / backdrop compute / render-pass blur trade-offs on Adreno 825 | `TODO` | Codex / Antigravity | Verify Liquid Glass visual accuracy & FPS |
| `T-015` | Verify host page-size safety (`sysconf(_SC_PAGESIZE)`) & audio/haptic/network regressions on device | `TODO` | Antigravity / Codex | Confirm no regressions |

## Phase 4 — Upstream `v0.6` Sync
| ID | Task | Status | Owner | Notes / Output |
| --- | --- | --- | --- | --- |
| `T-016` | Sync with `tiann/iDroid` `v0.6` (`bb5e85dd`) using `sync/v0.6` branch workflow (`UPSTREAM.md`) | `DONE` | Antigravity | Merged cleanly into `ihyper`; `upstream-main` & `main` fast-forwarded to `v0.6` |
| `T-017` | Sync with future `tiann/iDroid` updates (`v0.6+` / `v0.7`) using `sync/*` branch workflow | `TODO` | Antigravity / Codex | Watch `upstream/main` |
