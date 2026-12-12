# HANDOFF.md — Agent-to-Agent Session Handoff

**Last Updated:** 2026-12-12 22:00 (+07:00)
**Updated By:** Google Antigravity
**Active Branch:** `ihyper` (tracking `origin/ihyper` at `https://github.com/duykhang020806/iHyper.git`)
**Base Upstream Commit:** `bb5e85dde574eee6d9bfb25d044f6c4ae754efa7` (`v0.6`)

---

## 1. Current State Summary
- **Phase 3 Optimizations Implemented on `ihyper` (`eb41620`, `8dde1bd` — awaiting CI build & live ADB bench):**
  - `gpu/patches/metal2vulkan/0038`: `StorageMode::Memoryless` non-sampled/non-compute/non-resolve attachments marked `TRANSIENT_ATTACHMENT` + `LAZILY_ALLOCATED` + interrupt-safe `STORE_OP_DONT_CARE`. Cargo tests (`pass` 3/3, `render_pass` 8/8, `floor` 48/48) passed locally.
  - `gpu/patches/metal2vulkan/0039`: `BGRA10_XR` multi-attachment raster-order shader blend emulation (`ordered_shader_blend`) when `MaxFragmentDualSrcAttachments = 1` (Adreno 825), allowing `WidgetRenderer_` under `RB_DISABLE_GPU=0`. Cargo `check` passed (`0` errors).
  - `gpu/host/frame_hint.hpp`: Production ADPF thread filtering (excludes `reims-vgpu.grap` shader compiler workers, caps active threads <= 12, uses 80% period target, clamps 3x period compile outlier spikes).
  - `app/jni/display.c`: `ANATIVEWINDOW_FRAME_RATE_COMPATIBILITY_FIXED_SOURCE` when `g_rate >= 90 Hz`.
  - `kernel/proc.*`, `kernel/main.cpp`: `--guest-env-for PROG:KEY=VAL` per-program env override support.
  - `app/src/dev/ihyper/panel/Gpu.java`: Auto-enables `RB_DISABLE_GPU=0`, `CA_DISABLE_COMPUTE_BLUR=0`, `CA_DISABLE_BACKDROP_COMPUTE=0`, and `--surface-ram 2048` on qualifying Adreno (`SM8*` / `QCS8*`, non-Turnip, >= 7.5 GiB RAM); skips `-v` IPC timing overhead when `gpu-host.args` is empty.
- **Independent `iHyper` Rebrand & CI Pipeline (`T-006`, `T-007`, `T-008` DONE):**
  - Rebranded package ID (`dev.ihyper.panel`), display socket (`@ihyper-display`), GPU socket (`@dev.ihyper.panel.gpu`), app label (`iHyper`), update repo (`duykhang020806/iHyper`), palette (`#080D1A` / `#38BDF8` accent), custom geometric prism icons (`tools/gen_logo.py`, `assets/ihyper-logo.svg`, monochrome vector, `BootAnimation.java`), and dev/perf scripts (`PKG=${IDROID_PKG:-dev.ihyper.panel}`).
  - Host Java tests (`TorchLinkTest`, `InstallJobsTest`, `BootStatsTest`, `ExitSummaryTest`, `PhoneDisplayTest`) compiled and passed locally on JDK 24 (`--release 8`).
  - `.github/workflows/apk.yml` rewritten for public `ubuntu-24.04` runners, hydrating unmodified iOS-SDK guest Mach-O binaries from SHA256-verified `tiann/iDroid` `v0.6` APK, and publishing GitHub Releases on `v*` tags (with debug keystore fallback warning if `ANDROID_KEYSTORE` secret is unset).

---

## 2. Exact Next Steps for Next Agent (Codex or Antigravity)
1. **Monitor GitHub Actions (`APK`, `GPU patches`, `Test`) & Push Release Tag `v0.6.0.1` (`T-009`):**
   - Verify CI passes on `ihyper`, push release tag `v0.6.0.1`, confirm release APK appears on `https://github.com/duykhang020806/iHyper/releases`.
2. **ADB Side-by-Side Install & Device Verification (`T-009`..`T-015`):**
   - Download built `iHyper-v0.6.0.1.apk`, `adb -s 20485178 install` alongside `dev.idroid.panel`, verify Settings/About/launcher icon/boot animation/side-by-side isolation (`58G` free storage constraint on `20485178`).
3. **Checkpoint (`TASKS.md`, `BENCHMARKS.md`, `HANDOFF.md`, `CHANGELOG.md`, `git commit -s`) after ADB verification.**
