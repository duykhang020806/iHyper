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
