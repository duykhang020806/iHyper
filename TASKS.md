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
| `T-009` | Verify full APK build (GitHub Actions `ubuntu-24.04` pipeline + release) & install side-by-side with `dev.idroid.panel` via ADB | `DONE` | Antigravity | Published `v0.6.0.1` release (`48988939247`), installed `dev.ihyper.panel` side-by-side with `dev.idroid.panel` on `20485178` & booted full iOS 27.2.1 |

## Phase 3 — Targeted Performance Optimizations (Adreno 825 & HyperOS)
| ID | Task | Status | Owner | Notes / Output |
| --- | --- | --- | --- | --- |
| `T-010` | Implement & ADB-verify HyperOS 120 Hz frame-rate strategy (`ASurfaceTransaction_setFrameRateWithChangeStrategy` + `PanelView` surface pacing) | `DONE` | Antigravity | `FIXED_SOURCE` >=90 Hz verified live on `20485178` (`120 Hz` mode active, `95.6 FPS` home, `107.7 FPS` CC) |
| `T-011` | Implement & ADB-verify `VK_IMAGE_USAGE_TRANSIENT_ATTACHMENT_BIT` (`LAZILY_ALLOCATED`) for Memoryless attachments in `gpu/patches/metal2vulkan` | `DONE` | Antigravity | Patch `0038` passed Cargo unit tests, `GPU patches` CI (`48984868050`), & live iOS 27.2.1 boot/UI on Adreno 825 |
| `T-012` | Test enabling SwiftUI RenderBox GPU (`RB_DISABLE_GPU` toggle/removal) on Adreno 825 and verify stability + Status Bar/UI smoothness | `DONE` | Antigravity | Patch `0039` + `--guest-env-for WidgetRenderer*:RB_DISABLE_GPU=1` verified `0` UI refusals & crisp News widget (`today_ihyper_nofh_wfix.png`), added to `Gpu.java` for `v0.6.0.2` |
| `T-013` | Profile tab/app open-close stalls (`gpu-host --trace`, `ikernel --log frames`, `#671` completion waits) and optimize compile/cache/surface-RAM defaults | `DONE` | Antigravity | Settings open/close `18.2 -> 45.0 FPS` (`58.4 FPS` active, `med 8.33 ms`); `frame_hint.hpp` updated in `v0.6.0.2` to prioritize `[self, m2v-submit, m2v-complete, reims-vgpu.wind, reims-vgpu.rt-h]` within HyperOS 5-thread cap |
| `T-014` | Evaluate compute blur / backdrop compute / render-pass blur trade-offs on Adreno 825 | `DONE` | Antigravity | `highPerfAdreno` enabled `RB_DISABLE_GPU=0` + `CA_DISABLE_COMPUTE_BLUR=0` + `CA_DISABLE_BACKDROP_COMPUTE=0` -> Liquid Glass CC `107.7 FPS` (`>16.8ms=0/52`) |
| `T-015` | Verify host page-size safety (`sysconf(_SC_PAGESIZE)`) & audio/haptic/network regressions on device | `TODO` | Antigravity / Codex | Formal regression sweep on audio/haptics/network in future pass (`4096` host page size verified) |
| `T-018` | Port safe kernel/network/fwprep fixes from `castorifet/SukiDroid` (`COPY_INTERFACE` `IFXNAMSIZ=24`, global IPv4+IPv6 QUIC fallback, `CFNetworkHTTP3Override=2`, `panel_artwork()`) | `DONE` | Antigravity | Applied in `kernel/bsd_net.cpp`, `kernel/iokit.cpp`, `tools/fwprep/{data,launchd,data_test}.go` (avoided `iDroid-Lite` visual downgrades per `DEC-005`) |
| `T-019` | Evaluate enabling Dynamic Island (`2556` + `YlEtTtHlNesRBMal1CqRaA`) directly on `iPhone14,7` iOS 27.2.1 firmware | `DONE` | Antigravity | Status bar shifts to Island spacing without crash, but `SBSystemAperture` Live Activities do not render on `iPhone14,7` (`D27AP`); restored clean stock `iPhone14,7` state |
| `T-020` | Split `reims-vgpu` 15-byte thread `comm` collisions (`0021`), tier ADPF + P-core placement in `gpu-host`, and add UI/background CPU placement in `ikernel` | `DONE` | Antigravity | Patch `0021` (`cmp-`/`rng`/`ctrl`/`rfsh`/`q-`), `frame_hint.hpp` tiered 5-slot ADPF, `gpu-host.cpp`/`display_out.hpp` `-8`/P-core placement, `kernel/proc.cpp` `-6`/`-3`/`+4` guest tiers; verified on `20485178` |
| `T-021` | Make `kRgfxAccelMethodFree` async (`rel-worker`) and verify live 60s Liquid Glass compute flags on Adreno 825 | `DONE` | Antigravity | `b545dbb` cut `4/0x102` blocks `527.3 ms -> 0.4 ms max` (`64.9 FPS`, `p95 33.30 ms`, `>50ms 74->45`); `90638cd` restored `CA_DISABLE_BACKDROP_COMPUTE=0` (`versionCode=329`, `6` ARM64 host tests `RC=0`) |

## Phase 4 — Upstream `v0.6` Sync
| ID | Task | Status | Owner | Notes / Output |
| --- | --- | --- | --- | --- |
| `T-016` | Sync with `tiann/iDroid` `v0.6` (`bb5e85dd`) using `sync/v0.6` branch workflow (`UPSTREAM.md`) | `DONE` | Antigravity | Merged cleanly into `ihyper`; `upstream-main` & `main` fast-forwarded to `v0.6` |
| `T-017` | Sync with future `tiann/iDroid` updates (`v0.6+` / `v0.7`) using `sync/*` branch workflow | `TODO` | Antigravity / Codex | Watch `upstream/main` |
