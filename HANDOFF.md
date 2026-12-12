# HANDOFF.md — Agent-to-Agent Session Handoff

**Last Updated:** 2026-12-13 01:10 (+07:00)
**Updated By:** Google Antigravity
**Active Branch:** `ihyper` (tracking `origin/ihyper` at `https://github.com/duykhang020806/iHyper.git`)
**Base Upstream Commit:** `bb5e85dde574eee6d9bfb25d044f6c4ae754efa7` (`v0.6`)

---

## 1. Current State Summary
- **Async GPU Block Release & Live 60s Verification (`T-021` DONE):**
  - `b545dbb` (`gpu/host/gpu-host.cpp`) moved `kRgfxAccelMethodFree` (`RGFX_CMD_BLOCK_RELEASE` + `munmap`) off the hot IPC path onto background `rel-worker` (`nice 0`), eliminating `139–527 ms` synchronous `4/0x102` stalls (user 60s trace showed `149` calls = `3.5 ms` total, `0.4 ms` max burst; effective `64.9 FPS`, `med 8.33 ms`, `p95 33.30 ms`, `>50ms` drops `74 -> 45`).
  - Controlled `--trace` A/B proved keeping `(CA_DISABLE_COMPUTE_BLUR=0, CA_DISABLE_BACKDROP_COMPUTE=0)` beats disabling either flag on Adreno 825; `90638cd` restored `CA_DISABLE_BACKDROP_COMPUTE=0` in `app/src/dev/ihyper/panel/Gpu.java`.
  - Installed `90638cd` (`versionCode=329`, `0.6.0.1-7-g90638cd`, key `ab9825e4`) on `20485178`; `Test` (`49007220126`) + `APK` (`49007220199`) CI and all `6` ARM64 host tests passed (`RC=0`). Next shader bottleneck if further tuning is desired: `variable_blur_*_compute` (`517` CBs `>=16ms`) & `backdrop_capture_compute_tile_lph` (`508` CBs `>=16ms`) + `4/0x105` `Submit` bursts.
- **CPU Scheduling, ADPF & Thread-Prefix Optimization (`T-020` DONE):**
  - Persistent keystore `build/debug.keystore` (`ab9825e4`, GitHub Secret `ANDROID_KEYSTORE`) lets CI APKs upgrade `dev.ihyper.panel` directly via `adb install -r` without GitHub release tags or firmware data loss.
  - Added `reims-vgpu` patch `0021` (`#[cfg(target_os = "android")]`: `cmp-`, `rng`, `ctrl`, `rfsh`, `q-`) to break Linux 15-byte `comm` collisions (`reims-vgpu.grap`).
  - Updated `gpu/host/frame_hint.hpp` (`critical_tier`, keeping `m2v-blocks` and `cmp-` out of HyperOS's 5-thread ADPF cap), `gpu/host/gpu-host.cpp` + `display_out.hpp` (`-8` + P-cores `CPUs 2..7` on all render/decoder/display/IPC threads + 2s refresh), and `kernel/proc.cpp` (`backboardd`/`SpringBoard` `-6` + P-cores, `.app/` `-3` + P-cores, `WidgetRenderer*`/`.appex/`/indexers `+4`).
  - Verified on `20485178`: `6` ARM64 host tests `RC=0`, `Home` `83.2 FPS` (`med 8.33 ms`, `p95 16.65 ms`), `Spotlight` `83.7 FPS` (`med 8.33 ms`), `Settings open` `52.0 FPS` (`med 12.49 ms`), `Settings scroll` `86.9 FPS` (`med 8.33 ms`), `frame hint` `9.2–11.5 ms` during active drags.
- **Branch-only CI testing (`gh` CLI workflow ready, no release tag spam):**
  - `T-018` (`DONE`): Ported safe networking & display stability improvements from `castorifet/SukiDroid` (`COPY_INTERFACE` 24-byte `IFXNAMSIZ` packed struct, IPv4+IPv6 UDP:443 `ENETUNREACH` across all guest processes, `CFNetworkHTTP3Override=2` via `fwprep ensureGlobals`, and `iokit::panel_artwork()` for `--panel` status bar compatibility). Deliberately skipped `0xkabeno2/iDroid-Lite` transparency/motion cuts (`DEC-005`) and `crisazas/DarwinKMS` commits already merged into `v0.6` (`1e112cf`, `543a957`, `7b7fea0`, `abdb4e0`, `0aeb77c`, `aa5dbbc`).
  - `T-019` (`DONE`): Tested enabling Dynamic Island (`artwork-device-subtype=2556`, `--panel 1179x2556`, `YlEtTtHlNesRBMal1CqRaA=1`, `ProductType=iPhone15,2` in `MobileGestalt.plist`) on `dev.ihyper.panel`. Status bar shifted to Island margins cleanly, while Lock Screen Timer Live Activities remained Lock-Screen-only (`SBSystemAperture` did not spawn on `iPhone14,7` `D27AP` firmware). Restored `dev.ihyper.panel` cleanly back to working stock `iPhone14,7` configuration.
- **Side-by-Side Device Verification & Release `v0.6.0.1` -> `v0.6.0.2` (`T-009`..`T-014` DONE):**
  - Published `v0.6.0.1` (`48988939247`) cleanly via Ubuntu 24.04 GitHub Actions (`iHyper-v0.6.0.1.apk`, `23,131,228` bytes, `sha256:30e418dc8c5c0db98f420a5c908a9bce9359117a698a2b6640d8f6880484029d`).
  - Installed `dev.ihyper.panel` (`versionCode=322`) alongside `dev.idroid.panel` (`versionCode=310`) on Redmi Turbo 4 Pro (`20485178`), full iOS 27.2.1 firmware installed (`39G` free on `/data/user/0`).
  - Live ADB verification (`Run 1` in `BENCHMARKS.md`):
    - **`control_center_liquid_glass`**: **`107.7 FPS`** (`med 8.33 ms`, `p95 16.65 ms`, `max 16.65 ms`, `>16.8ms=0/52`) vs `v0.6` baseline `40.8 FPS`.
    - **`home_android_input`**: **`95.6 FPS`** (`med 8.33 ms`, `>16.8ms=1/125`).
    - **`settings_open_close`**: **`45.0 FPS`** (`58.4 FPS` active `<120ms`, `med 8.33 ms`) vs `v0.6` baseline `18.2 FPS` (`med 54.12 ms`).
    - `--guest-env-for WidgetRenderer*:RB_DISABLE_GPU=1` eliminated `WidgetRenderer_` `primitive_gradient_fragment` refusal (`0` UI refusals, News headlines crisp in `today_ihyper_nofh_wfix.png`). Configured live inside `dev.ihyper.panel/files/ikernel.args` AND baked into `Gpu.java` + fixed 5-thread ADPF priority (`[self, m2v-submit, m2v-complete, reims-vgpu.wind, reims-vgpu.rt-h]`) in `frame_hint.hpp` for release `v0.6.0.2`.

---

## 2. Exact Next Steps for Next Agent (Codex or Antigravity)
1. **Monitor `tiann/iDroid` upstream (`T-017`)** using the `sync/*` branch workflow (`UPSTREAM.md`).
2. **Optional `T-015` regression sweep:** Verify audio/haptics/camera/network edge cases under sustained sessions and configure persistent `ANDROID_KEYSTORE` GitHub secret before future releases so OTA upgrades install in-place without uninstalling.
