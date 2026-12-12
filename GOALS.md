# GOALS.md — iHyper Optimization & Product Goals

**Project:** `iHyper` (independent fork of [`tiann/iDroid`](https://github.com/tiann/iDroid), formerly working name `OnyxDroid`)
**Primary Target Device:** Redmi Turbo 4 Pro (`Snapdragon 8s Gen 4` / `Adreno 825` / `HyperOS China ROM`)

---

## 1. Core Identity & Coexistence Goals
- **Parallel Installation:** Build and maintain `iHyper` as a completely separate Android app from official `iDroid` (`dev.idroid.panel`), with its own:
  - Android package ID (e.g., `dev.ihyper.panel`)
  - Application label (`iHyper`), launcher icon, and boot animation/branding (compliant with `TRADEMARKS.md` and `GPL-3.0-or-later`)
  - Dedicated signing keystore (never reusing official iDroid's private key)
  - Isolated app sandbox/data directory so users can keep updating official `iDroid` APKs without affecting `iHyper`
- **Upstream Compatibility:** Keep all `iHyper` customizations cleanly separated in Git so upstream releases (`v0.6`, `v0.7`, etc.) can be analyzed, tested on `sync/*` branches, and merged without losing optimizations.

---

## 2. Primary Performance & Smoothness Goals (Redmi Turbo 4 Pro / Adreno 825)
1. **Smooth Liquid Glass, Control Center & Status Bar Animations:**
   - Eliminate frame drops when dragging Control Center, pulling down the Status Bar, and rendering multi-layer blurred/refractive UI (`Liquid Glass`).
   - Evaluate safely re-enabling SwiftUI GPU RenderBox (removing `RB_DISABLE_GPU=1` where verified pixel-clean and stable on Adreno 825).
   - Reduce DRAM bandwidth pressure for Core Animation `Memoryless` scratch attachments using `VK_IMAGE_USAGE_TRANSIENT_ATTACHMENT_BIT` (`LAZILY_ALLOCATED` + `STORE_OP_DONT_CARE`) as documented in `docs/gpu/in-place-attachment-reads.md`.
   - Profile and reduce compute-kernel / render-pass blur overhead (`backdrop capture` & `variable blur`) on Adreno 825.
2. **Fast, Jitter-Free App / Tab Open & Close Animations:**
   - Minimize first-open shader compilation stalls (`CA_DISABLE_PRECOMPILED_PIPELINES=1` warm-up / pipeline cache efficiency / compile pool scheduling).
   - Reduce IPC and GPU completion-wait latency (`#671`) between `SpringBoard`/`backboardd`/`ikernel`/`gpu-host`.
   - Preserve native iOS interactive zoom & drag-following animations unless the user explicitly approves an alternative.
3. **HyperOS China ROM 120 Hz & Frame-Pacing Stability:**
   - Prevent HyperOS from dropping `PanelView` / `DisplayLink` down to 60 Hz during or right after touch interactions (use `ASurfaceTransaction_setFrameRateWithChangeStrategy` on API 31+ and proper surface hints).
   - Minimize CPU/thermal throttling by offloading CPU-bound rendering paths to Adreno 825 wherever safe and verified.
4. **Device & Runtime Correctness:**
   - Ensure kernel host-page-size alignment (`sysconf(_SC_PAGESIZE)`) and stable memory/IPC behavior on the device's Linux kernel.
   - Verify and maintain working audio, haptics, sensors, and outbound networking/DNS without breaking upstream behavior.

---

## 3. Measurable Acceptance Criteria
Every optimization MUST be backed by before/after ADB measurements in `BENCHMARKS.md`:
- **No regression** in boot time, app stability, or pixel correctness (no FlexRender SRAM corruption).
- **Measurable improvement** in median FPS, P95 frame time, and frame-gap spikes across:
  - Home screen page drag & flick
  - App/tab open & close transitions
  - Control Center / Status Bar Liquid Glass drag
  - Sustained 120 Hz lock stability on HyperOS China ROM
