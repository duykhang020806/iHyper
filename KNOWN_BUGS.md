# KNOWN_BUGS.md — Known Issues, Root Causes & Tracked Workarounds

Track device-specific issues (Redmi Turbo 4 Pro / Adreno 825 / HyperOS China ROM) alongside relevant upstream `tiann/iDroid` limitations (`KNOWN-ISSUES.md`).

---

## 1. Active Performance Bottlenecks on Redmi Turbo 4 Pro (Observed by User)
| ID | Symptom | Likely Technical Root Cause (Verified in Code) | Status | Target Task |
| --- | --- | --- | --- | --- |
| `BUG-001` | Lag when dragging Liquid Glass animations & Control Center | `v0.6` disables `CA_DISABLE_COMPUTE_BLUR=1` and `CA_DISABLE_BACKDROP_COMPUTE=1` in `Gpu.java`, holding Control Center at `40.8 FPS` (`med 24.98 ms`). Enabling compute blur on Adreno 825 (with `RB_DISABLE_GPU=0`) raises CC to **`108.9 FPS`** (`med 8.33 ms`, `>33.5ms=0`). Memoryless scratch attachments still lack `TRANSIENT_ATTACHMENT` + `LAZILY_ALLOCATED` + `STORE_OP_DONT_CARE`. | `OPEN` | `T-011`, `T-014` |
| `BUG-002` | `WidgetRenderer_` fails when `RB_DISABLE_GPU=0` (`RB_DISABLE_GPU=1` hurts UI/CC FPS) | Under `RB_DISABLE_GPU=0`, `WidgetRenderer_` refuses `primitive_color_fragment` and `primitive_gradient_fragment` with `DualSourceBlending` (`MaxFragmentDualSrcAttachments required: 2, available: 1`) on Adreno 825, causing Today View News text to go blank while `RB_DISABLE_GPU=0` + CA compute boosts Control Center to `108.9 FPS` & Settings to `44.5 FPS`. | `OPEN` | `T-012` |
| `BUG-003` | Lag/stutter when opening & closing tabs / apps | `CA_DISABLE_PRECOMPILED_PIPELINES=1` + `CA_DISABLE_COMPRESSED_CG_IMAGES=1` force runtime shader compilation via Qualcomm `libllvm-qgl`; IPC + completion-wait stalls (upstream `#671`). Live `v0.6` `gpu-host.log` also shows median `20.5–39.6 ms` swap-to-picture (spikes to `117.6–137.6 ms`) vs `6.25 ms` target. | `OPEN` | `T-013` |
| `BUG-004` | HyperOS 60 Hz refresh drops / thermal throttling | HyperOS drops refresh rate to 60 Hz when idle/untouched (`gpu/README.md` L200-201). `v0.6` `display.c` + `Gpu.allowedRate` added rate pacing, needs live benchmark verification on `OS4.0.4.0.XOLCNXM`. | `OPEN` | `T-010` |
| `BUG-005` | Background extension crash loops in `v0.6` (`YouTube` `WidgetKitExtension` `SIGILL`, system widget extensions `SIGKILL`) | Observed in live `v0.6` `ikernel.log`: `YouTube WidgetKitExtension.appex` hits `signal 4 code 1` repeatedly, while `PassbookWidgetsExtension-iPhone`, `ScreenTimeWidgetExtension`, `MercuryPosterExtension` die with host signal 9. Respawning extensions steals CPU/IPC bandwidth during UI animations. | `OPEN` | `T-013`, `T-015` |
| `BUG-006` | `cameracaptured` refused pipeline spam / missed 50 ms present copies | Observed in live `v0.6` `gpu-host.log`: `cameracaptured` hits refused compute pipeline `rwppCornerResponseShort`, and `no copy of surface 1/2's present after 50 ms`. | `OPEN` | `T-013` |

---

## 2. Relevant Upstream Limitations (from `KNOWN-ISSUES.md` at `78d374c`)
- **Wi-Fi / Cellular UI indicators:** iOS shows Wi-Fi off / no cellular service even when outbound internet works via Android (`#96`, `#235`).
- **DNS / `getaddrinfo()` in some apps:** `#210` affects some apps using `libcurl` / non-`Network.framework` DNS.
- **Navigation gesture conflict:** Android right-edge Back maps to iOS Home (`#87`), blocking iOS apps' right-edge forward swipe.
- **App Store encrypted apps:** Only unencrypted `.ipa` developer/test builds can run (`README.md`).
- **Completion wait stalls (`#671`):** Heavy GPU/UI apps can stall on command-buffer completion waits.
- **Audio / Haptics / Network on device:** Need live ADB verification in `T-004` (historical `deja:3d546550` noted user experienced missing network/audio/haptics before checking v0.5 updates — re-verify current state).
