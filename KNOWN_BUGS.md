# KNOWN_BUGS.md — Known Issues, Root Causes & Tracked Workarounds

Track device-specific issues (Redmi Turbo 4 Pro / Adreno 825 / HyperOS China ROM) alongside relevant upstream `tiann/iDroid` limitations (`KNOWN-ISSUES.md`).

---

## 1. Active Performance Bottlenecks on Redmi Turbo 4 Pro (Observed by User)
| ID | Symptom | Likely Technical Root Cause (Verified in Code) | Status | Target Task |
| --- | --- | --- | --- | --- |
| `BUG-001` | Lag when dragging Liquid Glass animations & Control Center | `v0.6` disables `CA_DISABLE_COMPUTE_BLUR=1` and `CA_DISABLE_BACKDROP_COMPUTE=1` in `Gpu.java`, holding Control Center at `40.8 FPS` (`med 24.98 ms`). Fixed in `iHyper`: `highPerfAdreno` enables GPU compute blur + `RB_DISABLE_GPU=0` + `0038` Memoryless `TRANSIENT_ATTACHMENT`/`LAZILY_ALLOCATED` -> **`107.7 FPS` (`med 8.33 ms`, `>16.8ms=0/52`)** verified on `20485178`. | `MITIGATED` | `T-011`, `T-014` |
| `BUG-002` | `WidgetRenderer_` fails when `RB_DISABLE_GPU=0` (`RB_DISABLE_GPU=1` hurts UI/CC FPS) | `metal2vulkan` `0039` resolved `primitive_color_fragment` (`BGRA10_XR`), while `primitive_gradient_fragment` on `WidgetRenderer_` still requires `MaxFragmentDualSrcAttachments=2 > 1`. Resolved cleanly via `--guest-env-for WidgetRenderer*:RB_DISABLE_GPU=1` (verified `0` UI refusals & crisp News headlines in `today_ihyper_nofh_wfix.png`, built into `Gpu.java` in `v0.6.0.2`). | `MITIGATED` | `T-012` |
| `BUG-003` | Lag/stutter when opening & closing tabs / apps | `Settings` open/close improved from `18.2 FPS` (`med 54.12 ms`) -> **`45.0 FPS` (`58.4 FPS` active, `med 8.33 ms`)**. Remaining `100–240 ms` spikes stem from `CA_DISABLE_PRECOMPILED_PIPELINES=1` + completion waits (`#671`); `v0.6.0.2` adds exact 5-thread ADPF priority (`m2v-submit`, `m2v-complete`, `reims-vgpu.wind`, `reims-vgpu.rt-h`). | `MITIGATED` | `T-013` |
| `BUG-004` | HyperOS 60 Hz refresh drops / thermal throttling | `display.c` uses `FIXED_SOURCE` above `90 Hz`; sustained heavy thermal load (`47.6°C` skin) still lowers CPU clocks unless cooled. | `MITIGATED` | `T-010` |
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
