# PLAN.md — Master Execution Roadmap

This plan governs multi-agent execution across **ChatGPT Codex** and **Google Antigravity**. Tasks are tracked in `TASKS.md`.

---

## Phase 0 — Governance, Shared State & Git Workflow (Current)
- **Objective:** Establish persistent shared state (`AGENTS.md`, `GOALS.md`, `PLAN.md`, `TASKS.md`, `HANDOFF.md`, `DECISIONS.md`, `DEVICE.md`, `BENCHMARKS.md`, `UPSTREAM.md`, `KNOWN_BUGS.md`, `CHANGELOG.md`), lock `upstream` (`tiann/iDroid`), create `ihyper` fork branch, and connect the user's GitHub fork (`iHyper`).
- **Exit Criteria:** All 11 state files committed on `ihyper`; GitHub `origin` remote pointing to user's `iHyper` fork; `upstream` (`tiann/iDroid`) preserved untouched with push disabled.

## Phase 1 — Live Device Audit & ADB Baseline (Read-Only / Non-Destructive)
- **Objective:** Connect Redmi Turbo 4 Pro via ADB, capture live `DEVICE.md` facts (Android/HyperOS version, kernel, Vulkan driver version, installed iDroid APK & `files/` configs, free storage), and record reproducible baseline metrics in `BENCHMARKS.md`.
- **Exit Criteria:** `DEVICE.md` fully verified via live ADB (no `[PENDING ADB]` fields); baseline JSON/CSV metrics saved locally (git-ignored under `build/diagnostics/`) and summarized in `BENCHMARKS.md`.

## Phase 2 — Independent `iHyper` Brand, Package & Build Pipeline
- **Objective:** Rebrand and isolate the Android app so it installs side-by-side with official `dev.idroid.panel`:
  - Package ID (`dev.ihyper.panel`), JNI symbols (`app/jni/display.c`), providers/authorities/sockets/actions.
  - App name (`iHyper`), custom launcher icon & boot picture (`tools/gen_logo.py`, `BootAnimation.java`, `app/res/`).
  - Dedicated debug/release keystore handling and CI workflow (`.github/workflows/apk.yml` adjusted for `ihyper` / `main` on the user's fork, preserving macOS `xcode-27` full build).
  - Hybrid WSL2/Linux/Docker or GitHub Actions build verification.
- **Exit Criteria:** `iHyper` APK builds cleanly, installs alongside official `dev.idroid.panel` via ADB without conflict, and boots cleanly to Home Screen.

## Phase 3 — Targeted Performance Optimizations (Adreno 825 & HyperOS)
Execute one isolated hypothesis at a time, benchmarking after each change:
1. **HyperOS 120 Hz & DisplayLink Frame Pacing:** Ensure `ASurfaceTransaction_setFrameRateWithChangeStrategy` and `PanelView` surface rate hints keep 120 Hz steady on HyperOS China ROM.
2. **GPU Memory Bandwidth (`TRANSIENT_ATTACHMENT`):** Implement/test `VK_IMAGE_USAGE_TRANSIENT_ATTACHMENT_BIT` + `LAZILY_ALLOCATED` for Core Animation `Memoryless` scratch attachments in `gpu/patches/metal2vulkan` (per `docs/gpu/in-place-attachment-reads.md`).
3. **SwiftUI RenderBox on GPU:** Test removing `RB_DISABLE_GPU=1` on Adreno 825 (toggleable via Settings/args first, then default if 0 corruption & no crashes) to accelerate Status Bar, widgets, and Liquid Glass UI elements.
4. **Tab / App Open-Close & Pipeline Warm-up:** Profile `gpu-host --trace` & `ikernel --log frames` during tab/app open-close; optimize compile queue / pipeline cache persistence / completion-wait bottlenecks (`#671`) and surface RAM sizing (`--surface-ram`).
5. **Backdrop / Variable Blur Cost:** Profile `CA_DISABLE_COMPUTE_BLUR` / `CA_DISABLE_BACKDROP_COMPUTE` / render-pass blur paths on Adreno 825 to find the optimal speed-vs-visual fidelity balance.

## Phase 4 — Upstream Sync & Long-Term Maintenance (`v0.6+`)
- **Objective:** Whenever `tiann/iDroid` tags a new release (e.g. `v0.6`) or merges major GPU/kernel improvements on `upstream/main`, run the `sync/*` branch integration protocol in `UPSTREAM.md`, resolve conflicts, rebuild, and re-run ADB regression benchmarks before merging into `ihyper`.
