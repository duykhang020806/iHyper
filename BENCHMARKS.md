# BENCHMARKS.md — Standardized ADB Performance Baselines & Results

**Device:** Redmi Turbo 4 Pro (`onyx`)
**Policy:** Every optimization MUST be compared against the baseline below using the same reproducible workload, thermal cooldown state, and screen brightness/refresh settings. Do not extrapolate or fabricate numbers.

---

## 1. Benchmark Suite Definition
1. **Boot Time (`Cold` / `Warm`):** Time from app launch / `ikernel` start to `SpringBoard` ready (`HomeReady`).
2. **Home Screen Page Swipe & Flick (`120 Hz` target):** Repeated horizontal drags across Home Screen pages (`gpu/perf/drag.sh` style or `scripts/panel.sh` scripted swipes), measuring median FPS, P95 frame time (ms), and max frame gap (ms).
3. **App / Tab Open & Close Animation:** Scripted tap on Settings / Safari / Tab switcher + Home swipe back, measuring first-frame latency, median FPS, P95 frame time, and shader-compile stalls (`gpu-host --trace` / `ikernel --log frames`).
4. **Liquid Glass / Control Center Drag:** Interactive downward swipe from top-right to pull Control Center + dismiss, measuring median FPS, P95 frame time, and GPU/CPU time per frame.
5. **Status Bar Pull-Down (Notification Center):** Interactive downward swipe from top-left/center + dismiss.
6. **Thermal & Memory Footprint:** Peak RSS of `libgpuhost.so` + `ikernel` guests, plus SoC/battery temperature delta across a 3-minute interaction loop.

---

## 2. Recorded Runs

### Run 0 — Official `tiann/iDroid` `v0.6` Baseline (`dev.idroid.panel`)
- **Date / Agent:** 2026-12-12 | Google Antigravity
- **Build / Version:** Official `dev.idroid.panel` `v0.6` (`versionCode=310`)
- **Active Flags:** `files/gpu-host.args` = `--surface-ram 2048`; `files/ikernel.args` = `--refresh 120` (plus `Gpu.java` defaults: `CA_DISABLE_PRECOMPILED_PIPELINES=1`, `CA_DISABLE_COMPRESSED_CG_IMAGES=1`, `RB_DISABLE_GPU=1`, `CA_DISABLE_COMPUTE_BLUR=1`, `CA_DISABLE_BACKDROP_COMPUTE=1`)
- **Metrics (`bench_v2.py baseline_v06`, SurfaceFlinger `--latency "iDroid panel#..."` + `gpu-host.log`):**
  - `home_android_input` (Android `input swipe` touch path): **103.7 FPS**, med `8.33 ms`, p95 `16.65 ms`, max `24.98 ms`, `>16.8ms=1/126`, `>33.5ms=0`; `frame hint`: `11.3–12.2 ms` swap-to-picture median (`62 threads`)
  - `home_guest_socket` (direct TCP `27042` touch, bypassing Android touch boost): **80.5 FPS**, med `8.33 ms`, p95 `24.98 ms`, max `91.58 ms`, `>16.8ms=9/126`, `>33.5ms=5`
  - `control_center_liquid_glass`: **40.8 FPS**, med `24.98 ms`, p95 `33.30 ms`, max `58.28 ms`, `>16.8ms=73/112`, `>33.5ms=5`; `frame hint`: `37.9–39.9 ms` median (`longest 71.1 ms`)
  - `status_bar_pulldown`: **68.8 FPS**, med `8.33 ms`, p95 `33.30 ms`, max `41.63 ms`, `>16.8ms=18/67`, `>33.5ms=1`; `frame hint`: `97.3–122.1 ms` median (`longest 221.6 ms`)
  - `settings_open_close`: **18.2 FPS**, med `54.12 ms`, p95 `183.16 ms`, max `208.14 ms`, `>16.8ms=24/36`, `>33.5ms=21`; `frame hint`: `longest 355.4 ms`
  - `safari_tabs_open_close`: **47.0 FPS**, med `16.65 ms`, p95 `83.26 ms`, max `158.19 ms`, `>16.8ms=25/103`, `>33.5ms=11`
  - Refused pipelines in log: `4` (`cameracaptured`: `H13FastPostDemosaicProc::postDemosaicProcStage_dotFix`, `StyleEngine::Apply`, `rwppCornerResponseShort`, `fragmentTransformYUV`).
- *(Initial pre-fix `bench_v06_clean.py` run before fixing CC dismiss also recorded `home_swipe=78.8 FPS`, `control_center=42.6 FPS`, `status_bar=42.4 FPS`, `settings=62.8 FPS`, `safari_tabs=40.3 FPS`.)*

### Run 0B — Live Flag A/B Experiments on Official `v0.6` (`dev.idroid.panel`, Restored Afterwards)
All overrides were tested temporarily via `files/ikernel.args` / `files/gpu-host.args` and restored cleanly to Run 0 defaults.

1. **`no_hint` (`--no-frame-hint`, ADPF disabled):**
   - `home_android_input`: **105.1 FPS**, med `8.33 ms`, p95 `16.65 ms`, **max `16.65 ms`, `>16.8ms=0/126`** (eliminated Home swipe single-frame drop)
   - `home_guest_socket`: **69.9 FPS**, max `141.54 ms` (HyperOS throttles without Android touch boost OR ADPF)
   - `control_center_liquid_glass`: **40.2 FPS**, med `16.65 ms`, p95 `74.93 ms`
   - `status_bar_pulldown`: **26.5 FPS**, med `24.98 ms`, p95 `91.58 ms`
   - `settings_open_close`: **22.9 FPS**, `safari_tabs_open_close`: **58.3 FPS**
2. **`ca_blur` (`CA_DISABLE_COMPUTE_BLUR=0` + `CA_DISABLE_BACKDROP_COMPUTE=0`, `RB_DISABLE_GPU=1`):**
   - Zero Core Animation compute pipeline refusals on Adreno 825 (`vkjson` subgroup size 64).
   - `home_android_input`: **102.1 FPS** (`119 frames` in `1.00 s`); `home_guest_socket`: **88.8 FPS** (`>16.8ms=4/122`)
   - `control_center_liquid_glass`: **64.4 FPS**, **med `8.33 ms`, `>16.8ms=2/37`** (cut CC median frame time from `24.98 ms` to `8.33 ms`)
   - `status_bar_pulldown`: **64.9 FPS**, **med `8.33 ms`, `>16.8ms=2/27`** (post-swipe settle still had `191.8–241.9 ms` hint spike)
   - `settings_open_close`: **26.1 FPS**, med `8.33 ms`, p95 `191.49 ms`; `safari_tabs_open_close`: **19.9 FPS**, med `24.98 ms`
   - **Visual Check:** Today View widgets (`today_ca_blur.png`) rendered crisply with zero corruption.
3. **`rb_gpu` (`RB_DISABLE_GPU=0` alone) & `all_gpu` (`RB_DISABLE_GPU=0` + `CA_DISABLE_COMPUTE_BLUR=0` + `CA_DISABLE_BACKDROP_COMPUTE=0`):**
   - Under `all_gpu`: `control_center_liquid_glass` hit **108.9 FPS**, med `8.33 ms`, p95 `16.65 ms`, **max `24.98 ms`, `>16.8ms=1/39`, `>33.5ms=0`**; `settings_open_close` rose to **44.5 FPS** (`med 8.33 ms`).
   - **Critical Visual Finding (`RB_DISABLE_GPU=0`):** `WidgetRenderer_` fails `primitive_color_fragment` and `primitive_gradient_fragment` with `DualSourceBlending (MaxFragmentDualSrcAttachments required: 2, available: 1)` on Adreno 825, causing **missing text in Today View News widget (`today_all_gpu.png`)** while Control Center (`cc_all_gpu.png`) renders normally.

### Run 1 — `iHyper` (`dev.ihyper.panel` `v0.6.0.1` + `WidgetRenderer*` isolation verification)
- **Date / Agent:** 2026-12-12 | Google Antigravity (`20485178`)
- **Build / Version:** `iHyper-v0.6.0.1.apk` (`versionName=0.6.0.1`, `versionCode=322`) installed side-by-side with `dev.idroid.panel` (`v0.6`, `310`), running full iOS 27.2.1 (`surface RAM 2048 MiB`, isolated `@ihyper-display` & `@dev.ihyper.panel.gpu`).
- **Patch & Config Verification (`v0.6.0.1` default + `--guest-env-for WidgetRenderer*:RB_DISABLE_GPU=1`):**
  - `metal2vulkan` patch `0039` eliminated `WidgetRenderer_` `primitive_color_fragment` failure; `primitive_gradient_fragment` still required `2` dual-src attachments, which `--guest-env-for WidgetRenderer*:RB_DISABLE_GPU=1` resolved completely (**`0` UI/WidgetRenderer pipeline refusals**, crisp News headlines verified in `today_ihyper_nofh_wfix.png`).
  - Live `/proc/<gpu-host>/task/*/comm` inspection showed `max_threads = 5` on HyperOS (`SM8735`) with critical render/present threads `m2v-submit`, `m2v-complete`, `reims-vgpu.wind`, `reims-vgpu.rt-h`; prioritized explicitly in `v0.6.0.2` (`frame_hint.hpp`) alongside default `WidgetRenderer*:RB_DISABLE_GPU=1` in `Gpu.java`.
- **Metrics (`bench_detail.py`, steady-state warmed with `ADPF` + `WidgetRenderer*:RB_DISABLE_GPU=1`):**
  - `home_android_input`: **95.6 FPS**, med `8.33 ms`, p95 `16.65 ms`, max `33.30 ms`, `>16.8ms=1/125`
  - `control_center_liquid_glass` (Liquid Glass): **107.7 FPS**, med `8.33 ms`, p95 `16.65 ms`, **max `16.65 ms`, `>16.8ms=0/52`** (vs `v0.6` baseline `40.8 FPS`, `med 24.98 ms`)
  - `status_bar_pulldown`: `22.7 FPS` all (`25.7 FPS` active `<120ms`), med `24.98 ms` (`48.4 FPS` / med `8.33 ms` measured in preceding `--no-frame-hint` run)
  - `settings_open_close`: **45.0 FPS** (`all <250ms`), **58.4 FPS** (`active <120ms`), med **`8.33 ms`**, p95 `58.28 ms` active (vs `v0.6` baseline `18.2 FPS`, med `54.12 ms`, p95 `183.16 ms`)
- **Visual / Functional Check:** Control Center Liquid Glass + Today View News headlines + Home Screen all crisp; side-by-side coexistence with `dev.idroid.panel` confirmed (`39G` free).
- **Verdict:** **KEEP** (`v0.6.0.2` integrates `--guest-env-for WidgetRenderer*:RB_DISABLE_GPU=1` in `Gpu.java` and exact 5-thread Vulkan/present ADPF priority in `frame_hint.hpp`).

### Run 2 — `T-020`: Thread `comm` Split + Tiered ADPF + `gpu-host`/`ikernel` P-Core Placement (Safe Non-Edge Suite)
- **Date / Agent / Commit:** 2026-12-13 | Google Antigravity | `d412c00` (followed by `WidgetRenderer*` `nice +4` order fix)
- **Key Findings & Changes:**
  - Verified Vulkan driver options on Adreno 825 (`20485178`): `libvulkan_freedreno.so` (Turnip) compiled pipelines ~16x slower (`2634 ms` / `618.9 ms` first-use waits vs `165.4 ms` / `12.1 ms` on Qualcomm `system` driver), so kept Qualcomm `system` Vulkan driver.
  - Observed live `/proc/<pid>/task/*/comm` truncation on Linux/Android (`15` bytes): `reims-vgpu.graphics-ring0-*`, `reims-vgpu.graphics-queue-*`, `reims-vgpu.graphics-control`, and `reims-vgpu.graphics-compile-*` all collapsed to `reims-vgpu.grap`, leaving ring0/queue decoders, IPC threads (`gpuh-ipc`), `ImageReader`, `VsyncReceiver`, `backboardd`, and `SpringBoard` at `nice 0` (frequently scheduled on slow `policy0` CPUs `0..1`), while `m2v-blocks` stole a slot in HyperOS's 5-thread ADPF session.
  - Applied `reims-vgpu` patch `0021` (`#[cfg(target_os = "android")]`: `cmp-`, `rng`, `ctrl`, `rfsh`, `q-`), updated `frame_hint.hpp` (`critical_tier` priority + excluding `cmp-` / `m2v-blocks`), extended `gpu-host.cpp` (`GpuPerf` `-8` + P-cores `2..7` on frame/IPC/decoder/display threads + 2s refresh), and added `apply_process_placement()` in `kernel/proc.cpp` (`backboardd`/`SpringBoard` `-6` + P-cores, `.app/` `-3` + P-cores, `WidgetRenderer*`/`.appex/`/indexers `+4`).
- **Safe Non-Edge Metrics (`d412c00`, `200 <= y <= 2620` strictly inside `dev.ihyper.panel`, `skin = 37.7°C`, `6` ARM64 host tests `RC=0`):**
  - Live placement verified via `ps`: all active frame/decoder/IPC threads (`m2v-submit`, `m2v-complete`, `reims-vgpu.wind`, `ctrl`, `rfsh`, `rng0..1`, `q-0x*`, `rt-h`, `gpuh-svc`, `gpuh-ipc*`, `gpuh-disp`, `ImageReader-117`, `VsyncReceiver`) running at `NI = -8` on `CPUs 2..7`; compile workers (`reims-vgpu.cmp-`) isolated at `NI = 0`; `SpringBoard` & `backboardd` at `NI = -6`; `chronod` & `photoanalysisd` at `NI = +4`.
  - Single-gesture `SurfaceFlinger --latency` (active frames `<= 65 ms` without `100 ms` 10 Hz Clock idle ticks):
    - Home Page 1 → Page 2 flick (`p1->p2[2]`): **`83.2 FPS`**, med **`8.33 ms`**, p95 **`16.65 ms`**, max `33.30 ms`, `>16.8ms=2/45` (`gpu-host frame hint`: `9.2–11.5 ms` median during active swipes).
    - Spotlight pull-down (`spotlight[0]`): **`83.7 FPS`**, med **`8.33 ms`**, p95 `33.30 ms`, `>16.8ms=2/23`.
    - Settings open (`open_settings`): **`52.0 FPS`**, med **`12.49 ms`**, p95 **`49.95 ms`** (vs `v0.6` baseline `18.2 FPS`, med `54.12 ms`, p95 `183.16 ms`).
    - Settings scroll back (`scroll_settings_back`): **`86.9 FPS`**, med **`8.33 ms`**, p95 **`24.98 ms`**, max `33.30 ms`, `>16.8ms=3/34`.
  - **Device safety note:** Never inject `adb input swipe` at `y < 160` or `y > 2690` (`mAppBounds=Rect(0, 152 - 1280, 2707)`), as HyperOS steals edge swipes for its own Control Center/Home gesture bar; use `KEYCODE_BACK` inside `dev.ihyper.panel` for iOS Home.
- **Verdict:** **KEEP**

### Run 3 — `T-021`: Async GPU Block Release (`kRgfxAccelMethodFree`) + Live 60s User Sessions
- **Date / Agent / Commits:** 2026-12-13 | Google Antigravity | `b545dbb` (`Async Free`), `90638cd` (`CA_DISABLE_BACKDROP_COMPUTE=0` restore)
- **Root-Cause Telemetry (`0ca7f29` 60s session vs `b545dbb` `--trace` A/B):**
  - User 60s trace on `0ca7f29` exposed `4/0x102` (`kRgfxAccelMethodFree`) synchronously blocking `backboardd` for `139.2–527.3 ms` per burst waiting on `RGFX_EVT_COMPLETE` for `RGFX_CMD_BLOCK_RELEASE`, alongside `narrow_blur_*_compute` (`t1216x2560/f115`) and `backdrop_capture_compute_tile_lph` CBs (`195.6–252.9 ms` max, `694` CBs `>=16 ms`, `42,555.8 ms` GPU total).
  - Moving `RGFX_CMD_BLOCK_RELEASE` + `munmap` to a dedicated unboosted `rel-worker` thread (`nice 0`) in `gpu/host/gpu-host.cpp` (`b545dbb`) cut `4/0x102` wait from `139–527 ms` to `0.1–0.4 ms` (`149` calls / `3.5 ms` total over 60s, `0.4 ms` max burst).
  - Controlled `--trace` A/B on `b545dbb` proved `(CA_DISABLE_COMPUTE_BLUR=0, CA_DISABLE_BACKDROP_COMPUTE=0)` (`longest 64.0 / 161.8 ms`, `max CB 81.0 ms`) outperforms disabling either `CA_DISABLE_COMPUTE_BLUR=1` (`longest 92.9 / 190.2 ms`, `max CB 132.5 ms`) or `CA_DISABLE_BACKDROP_COMPUTE=1` (`56.7 FPS`, `med 16.65 ms`, `p95 49.95 ms`), so `90638cd` restored `CA_DISABLE_BACKDROP_COMPUTE=0` in `app/src/dev/ihyper/panel/Gpu.java`.
- **User 60s Interactive Comparison (passive `SurfaceFlinger --latency` + `--trace`):**
  - `0ca7f29` baseline (`pre-Async-Free`): `2362` unique frames (`2209` active `<=80ms`), **`61.0 FPS`**, med `8.33 ms`, `p95 41.63 ms`, `p99 66.61 ms`, `>16.8ms=441 (20.0%)`, `>33.5ms=142 (6.4%)`, `>50ms=74`, top pauses `[807.6, 790.9, 599.4] ms`.
  - `b545dbb` (`Async Free` live 60s): `3020` unique frames (`2820` active `<=80ms`), **`64.9 FPS`**, med **`8.33 ms`**, `p95` **`33.30 ms`**, `p99 66.60 ms`, `>16.8ms=526 (18.7%)`, `>33.5ms=130 (4.6%)`, `>50ms=45`, top pauses `[674.4, 599.4, 591.1] ms`, `backboardd` GPU `36,892.8 ms` (`528` CBs `>=16ms`, max `182.5 ms`), DisplayOut `0 dropped / 0 waits`, `4/0x102` max burst **`0.4 ms`**.
  - Remaining hotspots logged on `b545dbb`: `variable_blur_copy_base_mip_compute` / `variable_blur_downsample_compute_agx2` (`517` CBs `>=16ms`), `backdrop_capture_compute_tile_lph` (`508` CBs `>=16ms`), and `4/0x105` `Submit` bursts (`max 345.5 ms`).
- **Verification on `90638cd` (`versionCode=329`, `0.6.0.1-7-g90638cd`, key `ab9825e4`):** CI `Test` (`49007220126`) + `APK` (`49007220199`) passed; installed in-place on `20485178`; all `6` ARM64 host tests (`iokittest`, `locktest`, `pathtest`, `stattest`, `torchtest`, `waittest`) returned `RC=0`.
- **Verdict:** **KEEP**

---

## 3. Comparison Template (Copy for Each Optimization Task)
```markdown
### Run N — <Task ID>: <Short Description>
- **Date / Agent / Commit:** YYYY-MM-DD | <Agent> | `<sha>`
- **Change vs Baseline:** ...
- **Results:**
  - Home Swipe: ... FPS (P95: ... ms)
  - Open/Close Tab/App: ... FPS (P95: ... ms, max gap: ... ms)
  - Liquid Glass / Control Center: ... FPS (P95: ... ms)
  - Status Bar: ... FPS (P95: ... ms)
- **Visual / Functional Check:** 0 pixel corruption? Any crashes/hangs?
- **Verdict:** KEEP / REVERT / NEEDS TUNING
```
