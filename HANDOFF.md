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
- **Live ADB Device Audit (`T-004` DONE):**
  - Connected device: `20485178` (`REDMI Turbo 4 Pro`, `25053RT47C`, `onyx`, Android 17 / SDK 37, HyperOS `OS4.0.4.0.XOLCNXM`, Linux `6.6.118`, page size `4096`, `Adreno 825` `V@0800.75.1`, `120 Hz`).
  - Official `dev.idroid.panel` `v0.6` (`versionCode=310`) is installed with `--surface-ram 2048` and `--refresh 120`.
  - **Key `v0.6` lag clues observed in device logs (`DEVICE.md`, `KNOWN_BUGS.md`):**
    1. `gpu-host.log` ADPF frame hint (`75–91 threads`) shows **median 20.5–39.6 ms swap-to-picture** (max **117.6–137.6 ms**) vs `6.25 ms` target, plus `no copy of surface 1/2's present after 50 ms`.
    2. `v0.6` still disables RenderBox GPU (`RB_DISABLE_GPU=1`), precompiled pipelines, compressed CG images, compute blur, and backdrop compute in `Gpu.java`.
    3. `ikernel.log` shows `YouTube WidgetKitExtension.appex` crash-looping (`SIGILL`) and widget extensions getting `SIGKILL`, plus `cameracaptured` hitting refused pipeline `rwppCornerResponseShort`.
  - **Storage Warning:** `/data/user/0` has **`58G` free** (`174G / 232G` used). Installing a second full ~40–50 GB rootfs for `iHyper` will be tight unless storage is managed carefully.

---

## 2. Exact Next Steps for Next Agent (Codex or Antigravity)
1. **Run `T-005` (Reproducible `v0.6` Baseline Benchmark via ADB):**
   - Launch `dev.idroid.panel` (`v0.6`) on the connected Redmi Turbo 4 Pro (`20485178`) without modifying firmware/data.
   - Wait for boot & quiet CPU, then measure and record in `BENCHMARKS.md`:
     - Boot time
     - Home screen swipe/flick FPS + P95
     - App/Tab open & close (Settings / Safari tabs) FPS + P95 + max frame gap
     - Liquid Glass / Control Center drag & Status Bar pull-down FPS + P95
     - Live `gpu-host.log` `frame hint` / `display` stats and `libgpuhost.so` / `ikernel` RSS + thermal delta.
   - Note: Check `v0.6` commit `2340844` / `38565aa` / `18d73ad` (`frame_hint.hpp`, `display.c`, `PanelView.java`) to see if `75–91` threads in ADPF or `6.25 ms` target / `SurfaceControl` frame pacing is interacting poorly with HyperOS `OS4.0`.
2. **Confirm Storage Plan with User before `T-009`:**
   - Because `/data` only has `58G` free, confirm with the user before `iHyper` downloads a second ~11 GB IPSW + ~35–40 GB unpacked rootfs (or whether user will free space / export local IPSW first).
3. **Proceed to Phase 2 (`T-006`..`T-009`):**
   - Rebrand package ID (`dev.ihyper.panel`), JNI symbols (`app/jni/display.c`), app name (`iHyper`), icon/boot logo (`TRADEMARKS.md`), and verify GitHub Actions `apk.yml` build on `origin` (`ihyper` branch -> add `ihyper` to `apk.yml` push trigger or push to `ihyper` with updated trigger).
4. **Always checkpoint (`TASKS.md`, `HANDOFF.md`, `CHANGELOG.md`, `git commit -s`) after each small task.**
