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

### Run 0 — Official `tiann/iDroid` Baseline (`[BASELINE PENDING ADB]`)
- **Date:** Pending `T-004` / `T-005`
- **Build / Version:** Official installed `dev.idroid.panel` (check `versionName` via ADB)
- **Active Flags:** Default (`gpu-host.args` / `ikernel.args` as found on device — record verbatim)
- **Metrics:**
  - Boot to Home Screen: `[PENDING ADB]`
  - Home Page Swipe (median FPS / P95 ms): `[PENDING ADB]`
  - App / Tab Open & Close (first-run vs cached): `[PENDING ADB]`
  - Control Center / Liquid Glass Drag (median FPS / P95 ms): `[PENDING ADB]`
  - Status Bar Pull-Down (median FPS / P95 ms): `[PENDING ADB]`
  - `libgpuhost.so` RSS / Thermal note: `[PENDING ADB]`

*(Historical note: `deja:01a2686a` recorded earlier Codex v0.5 runs on this device showing Home swipe improving from ~57 FPS at 60 Hz to ~96 FPS at 120 Hz with `--surface-ram 2048`, while Settings open still stuttered. Those logs were under `C:\Users\as\Documents\ChatGPT\idroid\build\diagnostics\idroid-v05\` which is not present in this workspace; fresh baselines MUST be captured cleanly in `T-005`.)*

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
