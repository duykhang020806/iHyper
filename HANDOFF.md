# HANDOFF.md — Agent-to-Agent Session Handoff

**Last Updated:** 2026-12-12 20:33 (+07:00)
**Updated By:** Google Antigravity
**Active Branch:** `ihyper` (tracking `origin/ihyper` at `https://github.com/duykhang020806/iHyper.git`)
**Base Upstream Commit:** `bb5e85dde574eee6d9bfb25d044f6c4ae754efa7` (`v0.6`)

---

## 1. Current State Summary
- **GitHub Fork & Upstream `v0.6` Sync (`T-003`, `T-016` DONE):**
  - `origin` remote is `https://github.com/duykhang020806/iHyper.git`.
  - Upstream `v0.6` (`bb5e85d`) has been fast-forwarded on `upstream-main` and `main`, and cleanly merged via `sync/v0.6` into `ihyper`.
  - Both `ihyper` and `upstream-main` are pushed to `origin`.
- **Live ADB Device Audit & Baseline Benchmarks (`T-004`, `T-005` DONE):**
  - Connected device: `20485178` (`REDMI Turbo 4 Pro`, `25053RT47C`, `onyx`, Android 17 / SDK 37, HyperOS `OS4.0.4.0.XOLCNXM`, Linux `6.6.118`, page size `4096`, `Adreno 825` `V@0800.75.1`, `120 Hz`).
  - Official `dev.idroid.panel` `v0.6` (`versionCode=310`) is restored to clean original args (`--surface-ram 2048`, `--refresh 120`).
  - **`v0.6` Baseline + Flag A/B Discoveries (`BENCHMARKS.md`):**
    1. Official `v0.6` hits `103.7 FPS` (`med 8.33 ms`) on Home swipe, but drops to `40.8 FPS` (`med 24.98 ms`) on Control Center Liquid Glass and `18.2 FPS` (`med 54.12 ms`) on Settings open/close.
    2. Enabling Core Animation compute (`CA_DISABLE_COMPUTE_BLUR=0` + `CA_DISABLE_BACKDROP_COMPUTE=0`) + RenderBox GPU (`RB_DISABLE_GPU=0`) raises Control Center Liquid Glass to **`108.9 FPS`** (`med 8.33 ms`, `>33.5ms=0`) and Settings open/close to **`44.5 FPS`** (`med 8.33 ms`).
    3. **Important Blocker for `RB_DISABLE_GPU=0`:** `WidgetRenderer_` fails `primitive_color_fragment` and `primitive_gradient_fragment` with `DualSourceBlending` (`MaxFragmentDualSrcAttachments required: 2, available: 1`) on Adreno 825 (`vkjson` = `1`), blanking News widget headlines unless solved in `metal2vulkan` or isolated per-client.
    4. **`--no-frame-hint`** eliminated Home swipe single-frame drops (`105.1 FPS`, `max 16.65 ms`, `0 > 16.8 ms`) vs `62–90` thread ADPF sessions (`frame_hint.hpp`).
    5. Direct socket input (`home_guest_socket=80.5 FPS`) lags behind Android touch events (`home_android_input=103.7 FPS`), showing HyperOS 120 Hz / CPU boost depends on Android UI / touch / ADPF scheduling.
  - **Storage Warning:** `/data/user/0` has **`58G` free** (`174G / 232G` used). Installing a second full ~40–50 GB rootfs for `iHyper` will be tight unless storage is managed carefully.

---

## 2. Exact Next Steps for Next Agent (Codex or Antigravity)
1. **Implement Phase 1 Deep Adreno 825 + HyperOS Optimizations on `ihyper` (`T-010`..`T-014`):**
   - `gpu/patches/metal2vulkan`:
     - `VK_IMAGE_USAGE_TRANSIENT_ATTACHMENT_BIT` + `VK_MEMORY_PROPERTY_LAZILY_ALLOCATED_BIT` + `VK_ATTACHMENT_STORE_OP_DONT_CARE` (interrupt-safe) for eligible `StorageMode::Memoryless` scratch attachments (`T-011`).
     - Solve or isolate `WidgetRenderer_` 2-attachment `DualSourceBlending` refusal (`MaxFragmentDualSrcAttachments required: 2, available: 1`) so `RB_DISABLE_GPU=0` renders News/Today widgets crisply OR `gpu-host` keeps `RB_DISABLE_GPU=1` only for `WidgetRenderer_` while UI/SpringBoard/Settings get GPU RenderBox (`T-012`).
   - `gpu/host/frame_hint.hpp`: Filter ADPF thread set to critical render/present/active `reims-vgpu` threads (excluding compile workers & idle threads) (`T-013`).
   - `app/.../Gpu.java` + `DisplayLink.java` + `display.c`: Enable Adreno 825 tuned compute defaults (`CA_DISABLE_COMPUTE_BLUR=0`, `CA_DISABLE_BACKDROP_COMPUTE=0`, smart `RB_DISABLE_GPU`, `--surface-ram 2048` on >=12GB RAM) + HyperOS 120 Hz surface pacing (`T-010`, `T-014`).
2. **Proceed to Phase 2 (`T-006`..`T-009`):**
   - Rebrand package ID (`dev.ihyper.panel`), JNI symbols (`app/jni/display.c`), app name (`iHyper`), icon/boot logo (`TRADEMARKS.md`), update `.github/workflows/apk.yml` for `ihyper` builds/releases, verify CI build + side-by-side APK install!
3. **Always checkpoint (`TASKS.md`, `HANDOFF.md`, `CHANGELOG.md`, `git commit -s`) after each small task.**
