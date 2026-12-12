# HANDOFF.md — Agent-to-Agent Session Handoff

**Last Updated:** 2026-12-12 22:45 (+07:00)
**Updated By:** Google Antigravity
**Active Branch:** `ihyper` (tracking `origin/ihyper` at `https://github.com/duykhang020806/iHyper.git`)
**Base Upstream Commit:** `bb5e85dde574eee6d9bfb25d044f6c4ae754efa7` (`v0.6`)

---

## 1. Current State Summary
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
