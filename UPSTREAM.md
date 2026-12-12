# UPSTREAM.md — Upstream Sync & Regression Workflow

**Upstream Repository:** `https://github.com/tiann/iDroid.git` (remote name: `upstream`, push disabled: `no_push`)
**Local Upstream Mirror Branch:** `upstream-main` (never commit directly here)
**Fork Primary Branch:** `ihyper` (remote `origin` once configured for user's `iHyper` GitHub fork)
**Current Upstream Base:** `bb5e85dde574eee6d9bfb25d044f6c4ae754efa7` (`v0.6`)

---

## 1. Branch & Commit Separation Rules
1. Never push to `upstream`. Never rewrite `upstream-main`.
2. Keep `iHyper`-only patches (packaging/rebrand, device optimizations, `gpu/patches/*` additions, state docs) in **clean, single-purpose commits** with `Signed-off-by:` (`git commit -s`).
3. Keep `gpu/patches/` faithful to upstream patch-series discipline (`scripts/gpu-sources.sh save`) when modifying `reims-vgpu` or `metal2vulkan`.

---

## 2. Mandatory Upstream Sync Procedure (e.g. when `v0.6` releases)
Whenever `upstream/main` has new commits or a new release tag (such as `v0.6`):

1. **Fetch & Inspect Impact (Read-Only first):**
   ```sh
   git fetch upstream --tags
   git log --oneline upstream-main..upstream/main
   git diff --stat upstream-main..upstream/main
   ```
   - Review changes in `app/`, `kernel/`, `gpu/patches/`, `gpu/sources.lock`, `tools/fwprep/`, and `.github/workflows/`.
   - Identify whether any upstream commit already fixes or overlaps with an `iHyper` optimization (if upstream fixes it better, drop our redundant patch!).
   - Document the impact analysis in `HANDOFF.md` / `DECISIONS.md`.

2. **Update Mirror & Create Isolated Sync Branch:**
   ```sh
   git checkout upstream-main
   git merge --ff-only upstream/main
   git checkout -b sync/<tag-or-sha> ihyper
   git merge upstream-main   # or rebase if clean; merge preserves audit trail
   ```

3. **Resolve Conflicts Carefully:**
   - Never silently drop `iHyper` package ID / icon / signing isolation (`TRADEMARKS.md`) or `iHyper` shared state files.
   - Re-verify `gpu/sources.lock` and re-run `scripts/gpu-sources.sh` / patch checks if `gpu/patches/` changed.

4. **Build & Regression Test Before Merging to `ihyper`:**
   - Build full APK (GitHub Actions `apk.yml` or local hybrid build).
   - Install `iHyper` alongside official `iDroid` via ADB (verify no package collision).
   - Run ADB functional + benchmark regression tests (`DEVICE.md` & `BENCHMARKS.md`): boot, GPU rendering (`metalfetch` / UI sanity), audio, haptics, network, Home/Tab/Liquid Glass/Status Bar FPS.

5. **Finalize Sync:**
   - Merge `sync/<tag-or-sha>` into `ihyper` (`--no-ff` or fast-forward after clean test).
   - Update `UPSTREAM.md` (new base SHA/tag), `CHANGELOG.md`, `TASKS.md`, and `HANDOFF.md`.
   - Delete temporary `sync/<tag-or-sha>` branch once merged.

---

## 3. Sync History
| Date | Upstream Ref / SHA | Sync Branch | Outcome | Notes |
| --- | --- | --- | --- | --- |
| 2026-12-12 | `v0.5-33-g78d374c` (`78d374c7`) | Initial fork base | `DONE` | Created `upstream-main` and `ihyper` branches |
| 2026-12-12 | `v0.6` (`bb5e85dd`) | `sync/v0.6` -> `ihyper` | `DONE` | Clean merge (0 conflicts); pulled in ADPF `frame_hint.hpp`, `VK_EXT_shader_tile_image`, Qualcomm single-colour two-subpass, aligned IOSurface rows, Turnip UI, mDNSResponder, QuickActions, etc. |
