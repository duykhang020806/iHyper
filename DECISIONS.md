# DECISIONS.md — Architectural & Engineering Decisions

Log every non-obvious design choice here so neither ChatGPT Codex nor Google Antigravity re-debates settled decisions or repeats rejected approaches.

---

### `DEC-001` — Project Naming & Coexistence Identity
- **Date:** 2026-12-12
- **Status:** Accepted
- **Decision:** Name the independent fork **iHyper** (superseding temporary name `OnyxDroid`). Use an independent Android package ID (`dev.ihyper.panel` unless user prefers another), independent app label (`iHyper`), custom launcher/boot artwork, and a separate signing keystore.
- **Rationale:** Required by `TRADEMARKS.md` and Android's package/signature model so official `tiann/iDroid` (`dev.idroid.panel`) APKs can continue to be updated independently without signature conflicts or data loss.

### `DEC-002` — Git Branch & Remote Strategy
- **Date:** 2026-12-12
- **Status:** Accepted
- **Decision:**
  - `upstream` remote -> `https://github.com/tiann/iDroid.git` with push URL set to `no_push`.
  - `origin` remote -> user's GitHub fork (`iHyper`, pending remote URL).
  - `upstream-main` -> clean mirror of `upstream/main` (never edited directly).
  - `ihyper` -> main fork integration branch containing shared state, branding/packaging, and verified optimizations.
  - `sync/<ref>` -> temporary integration branch for testing new upstream releases/commits before merging into `ihyper`.
- **Rationale:** Guarantees upstream commits remain unpolluted and makes `v0.6+` merges/rebases predictable and revertible.

### `DEC-003` — Multi-Agent Shared State & Checkpoint Discipline
- **Date:** 2026-12-12
- **Status:** Accepted
- **Decision:** Both ChatGPT Codex and Google Antigravity share the 11 root state markdown files (`AGENTS.md`, `GOALS.md`, `PLAN.md`, `TASKS.md`, `HANDOFF.md`, `DECISIONS.md`, `DEVICE.md`, `BENCHMARKS.md`, `UPSTREAM.md`, `KNOWN_BUGS.md`, `CHANGELOG.md`) plus `deja` (v0.25.5) memory, and MUST checkpoint (`TASKS.md` + `HANDOFF.md` + `CHANGELOG.md` + `git commit -s`) after each small task.
- **Rationale:** Enables seamless handoff when either agent hits quota limits without requiring the user to re-explain context.

### `DEC-004` — Build Strategy for Full APK on Windows Host
- **Date:** 2026-12-12
- **Status:** Accepted (subject to refinement in `T-006`)
- **Decision:** Because iOS guest components (`reims-graphics.bundle`, `guest/audio`, `guest/dns`, `guest/installer`, `ISP.mediacapture`) require macOS + Xcode (`docs/building.md`), full clean APK builds should run via GitHub Actions (`.github/workflows/apk.yml` on `xcode-27` runner) on the user's `iHyper` fork, or via a hybrid local build when only host/Android/Rust layers change.
- **Rationale:** Avoids fragile cross-compilation hacks for iOS SDK components while keeping iteration fast.

### `DEC-005` — Preserve Interactive iOS Zoom & Drag Animations
- **Date:** 2026-12-12
- **Status:** Accepted (from prior user preference, recalled via `deja:01a2686a`, confirm if changed)
- **Decision:** Keep iOS's interactive zoom and finger-following animations when optimizing app/tab open-close and Control Center rather than stripping animations entirely; optimize GPU/compositor throughput and shader compilation instead.
- **Rationale:** User explicitly prefers smooth native-feeling interactive animations over disabling motion.

### `DEC-006` — `ubuntu-24.04` CI Build + SHA256-Verified Mach-O Asset Hydration
- **Date:** 2026-12-12
- **Status:** Accepted
- **Decision:** Rewrite `.github/workflows/apk.yml` to build all Android, NDK, Rust (`reims-vgpu`, `metal2vulkan`), Go (`fwprep`), and Turnip/libadrenotools targets on public `ubuntu-24.04` runners, while hydrating unmodified iOS-SDK guest Mach-O binaries (`reims-graphics.bundle`, `ISP.mediacapture`, `iDroidAudio.driver`, `idroid-installd`, `idroid-dns`, `clip/Payload`) from upstream `tiann/iDroid` `v0.6` APK (`sha256:a4b7cf4301c6d88008ebff44141356c4bcd71308b04e8a9189c143a6d7a6f31c`) with runtime `RGFX_VERSION` verification. Sign with `ANDROID_KEYSTORE` secret when configured, or fall back to an auto-generated keystore with a CI warning so tag releases work out of the box on forks.
- **Rationale:** Upstream `xcode-27` is a private self-hosted runner unavailable on public forks. Hydrating unchanged Apple-SDK binaries from a pinned SHA256 release yields clean, reproducible CI releases on standard GitHub-hosted runners.

### `DEC-007` — Adreno 825 + HyperOS Optimization Stack & Isolation Boundaries
- **Date:** 2026-12-12
- **Status:** Accepted
- **Decision:**
  - `gpu/patches/metal2vulkan/0038`: Mark eligible non-sampled, non-compute, non-resolve `StorageMode::Memoryless` targets `TRANSIENT_ATTACHMENT` + `LAZILY_ALLOCATED` with interrupt-safe `STORE_OP_DONT_CARE`.
  - `gpu/patches/metal2vulkan/0039`: Emulate multi-attachment `BGRA10_XR` blending via `raster_order` in `extended_unorm_color` so `WidgetRenderer_` renders under `RB_DISABLE_GPU=0` without exceeding `MaxFragmentDualSrcAttachments = 1`.
  - `gpu/host/frame_hint.hpp`: Filter ADPF thread membership in production to active host/display threads (`<= 12`, excluding shader compile workers) and clamp outlier compile spikes (`3 * period_ns`).
  - `app/jni/display.c`: Request `ANATIVEWINDOW_FRAME_RATE_COMPATIBILITY_FIXED_SOURCE` above `90 Hz` so HyperOS LTPO holds 120 Hz steadily.
  - `app/.../Gpu.java` + `kernel/proc.*`: Auto-enable `RB_DISABLE_GPU=0`, `CA_DISABLE_COMPUTE_BLUR=0`, `CA_DISABLE_BACKDROP_COMPUTE=0`, `--surface-ram 2048` on qualifying Adreno devices (`SM8*` / `QCS8*`, non-Turnip, >= 7.5 GiB RAM), and keep `--guest-env-for PROG:KEY=VAL` ready for surgical per-binary fallback if needed.
- **Rationale:** Matches live Redmi Turbo 4 Pro (`Adreno 825`) Vulkan hardware caps (`raster_order=1`, `LAZILY_ALLOCATED` memory type `8`, `MaxFragmentDualSrcAttachments=1`) and A/B benchmark findings (`108.9 FPS` Control Center).

### `DEC-008` — Fork Versioning Convention (`v<upstream>.<fork>`)
- **Date:** 2026-12-12
- **Status:** Accepted
- **Decision:** Use numeric 4-part tags `v0.6.0.1`, `v0.6.0.2`, ... (bumping from `v0.7.0.1` after syncing upstream `v0.7`), avoiding hyphenated release tags like `v0.6-ihyper.1`.
- **Rationale:** `UpdateCheck.java` truncates at `-` when comparing versions (`release()`), so numeric tags ensure self-update checks correctly distinguish sequential iHyper releases.
