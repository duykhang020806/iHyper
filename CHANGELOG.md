# CHANGELOG.md — iHyper Fork Changelog

All notable changes to the **iHyper** fork (packaging, shared state, optimizations, and upstream syncs) are recorded here chronologically.

---

## [Unreleased] — `ihyper` branch (based on `tiann/iDroid` `bb5e85d` / `v0.6`)

### Added
- **2026-12-12 (`v0.6.0.2` / `T-009`..`T-014` DONE):** Verified `iHyper-v0.6.0.1.apk` live side-by-side with `dev.idroid.panel` on Redmi Turbo 4 Pro (`20485178`) running full iOS 27.2.1 (`Control Center 107.7 FPS`, `max 16.65 ms`, `>16.8ms=0/52`; `Home 95.6 FPS`; `Settings open/close 45.0 FPS` / `58.4 FPS` active). Baked `--guest-env-for WidgetRenderer*:RB_DISABLE_GPU=1` into `Gpu.java` (eliminating News widget `primitive_gradient_fragment` blank text) and prioritized `[self, m2v-submit, m2v-complete, reims-vgpu.wind, reims-vgpu.rt-h]` inside `frame_hint.hpp` for HyperOS's 5-thread ADPF limit.
- **2026-12-12 (`v0.6.0.1` / `T-006`, `T-007`, `T-008`):** Rebranded Android app to **iHyper** (`dev.ihyper.panel`, `@ihyper-display`, `@dev.ihyper.panel.gpu`, `duykhang020806/iHyper`), created original prism branding & 120Hz canvas boot animation (`tools/gen_logo.py`, `BootAnimation.java`, `assets/ihyper-logo.svg`, `#080D1A`/`#38BDF8` accent), and rewrote `.github/workflows/apk.yml` to build & release full APKs on public `ubuntu-24.04` runners using SHA256-verified upstream `v0.6` Mach-O guest assets.
- **2026-12-12 (`T-010`..`T-014` impl):** Implemented Adreno 825 & HyperOS optimization stack on `ihyper`: `metal2vulkan` patches `0038` (Memoryless `TRANSIENT_ATTACHMENT` / `LAZILY_ALLOCATED`) and `0039` (`BGRA10_XR` raster-order blend for multi-attachment targets), `frame_hint.hpp` filtered ADPF thread reporting (`<= 12` non-compile threads + 3x spike clamp), `display.c` 120 Hz `FIXED_SOURCE`, `kernel/proc.*` `--guest-env-for PROG:KEY=VAL`, and `Gpu.highPerfAdreno` smart defaults.
- **2026-12-12 (`T-005`):** Captured full `v0.6` baseline and live A/B flag experiments (`--no-frame-hint`, `CA_DISABLE_COMPUTE_BLUR=0` + `CA_DISABLE_BACKDROP_COMPUTE=0`, `RB_DISABLE_GPU=0`, `all_gpu`) on Redmi Turbo 4 Pro (`20485178`) into `BENCHMARKS.md` and `KNOWN_BUGS.md`; restored `dev.idroid.panel` original args cleanly. Proved `all_gpu` boosts Control Center Liquid Glass from `40.8` → `108.9 FPS` while isolating `WidgetRenderer_` `MaxFragmentDualSrcAttachments (required: 2, available: 1)` visual bug on Today View News widget.
- **2026-12-12 (`T-003`, `T-004`):** Connected `origin` remote (`https://github.com/duykhang020806/iHyper.git`), pushed `ihyper` and `upstream-main`. Completed live read-only ADB audit on Redmi Turbo 4 Pro (`20485178`, `onyx`, Android 17, HyperOS `OS4.0.4.0.XOLCNXM`, Adreno 825, official iDroid `v0.6` installed, `58G` free); documented live `gpu-host.log` (`20.5–39.6 ms` median frame hint vs `6.25 ms`) and `ikernel.log` findings in `DEVICE.md` and `KNOWN_BUGS.md`.
- **2026-12-12 (`T-001`, `T-002`):** Initialized **iHyper** Git workflow (`upstream` remote locked to `no_push`, `upstream-main` mirror branch, `ihyper` development branch) and Persistent Shared Project State system (`AGENTS.md`, `GOALS.md`, `PLAN.md`, `TASKS.md`, `HANDOFF.md`, `DECISIONS.md`, `DEVICE.md`, `BENCHMARKS.md`, `UPSTREAM.md`, `KNOWN_BUGS.md`, `CHANGELOG.md`) for seamless multi-agent handoff between ChatGPT Codex and Google Antigravity.

### Changed
- **2026-12-12 (`T-016`):** Synced upstream `tiann/iDroid` `v0.6` (`bb5e85d`) via `sync/v0.6` into `ihyper` cleanly with zero conflicts; fast-forwarded `upstream-main` and `main` to `v0.6`.
- **2026-12-12:** Extended `AGENTS.md` with the mandatory Multi-Agent Startup Read Order, Checkpoint Protocol, and fork/device safety rules while keeping all upstream iDroid rules intact.
