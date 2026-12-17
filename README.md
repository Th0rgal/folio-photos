<p align="center">
  <img src="docs/icon.png" width="128" alt="Folio Photos">
</p>

<h1 align="center">Folio Photos</h1>

**Folio Photos** is a sovereign personal photo library built to aggregate photography from **Fuji cameras** (`b2://th0rgal-archives/pictures/fuji/`), **Canon archives**, **Android DCIM (Razr 60 Ultra)**, **iCloud Photos** (`icloudpd`), and **Google Photos** (Takeout + sidecars) into **Backblaze B2** as the canonical immutable archive — accelerated by an always-on **`dgx-spark`** hub over `lean-mesh`, with:

- **100% Lean 4 (`LeanUI`) Native Desktop App** — Wayland + Vulkan + FreeType/HarfBuzz matching **Orb Desktop & Scribe** (`IBM Plex Sans` + `Michelangelus` + `Lilex tnum`, Obsidian Dark `#141414` + Warm Paper Light `#FBFAF6` + `#0B0B0C` pure darkroom lightbox, collapsible `76%` frosted sidebar, Focus Mode `Ctrl+Shift+B`, bounded GPU texture LRU, `libturbojpeg` parallel/DCT fast decode & lossless `tjTransform` rotate/crop, and kernel-checked formal invariants in `FolioDesktop/Spec.lean`).
- **Native Kotlin + Jetpack Compose Android App** — matching **Monolith & Relay** (`Michelangelus` + `IBM Plex Sans` + `Lilex`, `orbPressClickable` spring feel, offline **Favorites Vault** pinning Tier-1 `2048px` renders + opt-in Tier-2 originals + optional `Pictures/Folio Favorites/` gallery mirror, WorkManager DCIM auto-backup, and **Motorola Razr 60 Ultra cover-screen mode** honoring the `220dp × 155dp` camera exclusion zone).
- **Conflict-Free Offline Sync** — Append-only Hybrid Logical Clock (HLC) CRDT op-log (`favorite`, `rotate_cw`, `crop`, `tags`, `albums`, `pin_original`, `hidden`) synced via `dgx-spark` (`lean-mesh`) and durably flushed to Backblaze B2 (`photos/sync/ops/<device>/*.jsonl.zst`).

---

## Desktop Previews (Pure Lean 4 + `LeanUI`)

| Orb Obsidian Dark | Warm Paper Light | Darkroom Lightbox & Fujifilm Recipe Inspector |
| :---: | :---: | :---: |
| ![Obsidian Dark](docs/desktop-dark.png) | ![Warm Paper Light](docs/desktop-light.png) | ![Darkroom Lightbox](docs/desktop-viewer.png) |

---

## Architecture

```text
folio-photos/
├── crates/
│   ├── folio-core/       # SHA-256 identity, HLC CRDT reducer, EXIF + Fujifilm MakerNotes,
│   │                     # Google Takeout / Apple .AAE parsers, libturbojpeg engine, SQLite WAL
│   ├── folio-daemon/     # Local Unix-socket daemon (folio-photosd), dgx-spark lean-mesh HTTP hub,
│   │                     # rclone Backblaze B2 indexer/flusher, Favorites Vault, folio-photos-cli
│   └── folio-ffi/        # UniFFI bridge compiling folio-core for Android arm64-v8a
├── desktop/              # Pure Lean 4 + LeanUI Wayland/Vulkan desktop app & Spec proofs
├── android/              # Native Kotlin + Compose Android & Razr 60 Ultra cover-screen app
├── deploy/dgx-spark/     # systemd units for hub, icloudpd timer, and nightly B2 snapshots
└── nix/                  # Nix flake, NixOS hub module, and Home Manager desktop module
```

---

## Quickstart

### 1. Build & Test Rust Core + Daemon + Hub
```bash
cargo test --workspace
```

### 2. Index Existing Backblaze B2 Archives (In-Place, Zero Re-Upload)
```bash
export FOLIO_B2_REMOTE="b2:th0rgal-archives"
folio-photosd index-b2 --prefix pictures/fuji --source fuji --dry-run
folio-photosd index-b2 --prefix pictures/fuji --source fuji
folio-photosd index-b2 --prefix pictures/canon --source canon
```

### 3. Ingest Local Folders, iCloud (`icloudpd`), or Google Takeout
```bash
folio-photosd import-dir ~/Pictures/fuji --source fuji
folio-photosd import-dir /var/cache/folio-photos/icloud-staging --source icloud
folio-photosd import-takeout ~/Downloads/Takeout/Google\ Photos
```

### 4. Run the Always-On `dgx-spark` Hub (`lean-mesh`)
```bash
folio-photosd hub --listen 0.0.0.0:8742
```
Or enable the NixOS module `services.folio-photos-hub.enable = true;` (or install the systemd units under `deploy/dgx-spark/`).

### 5. Build & Run the Pure Lean 4 Desktop App
```bash
nix build .#folio-photos
./result/bin/folio-photos --self-test
./result/bin/folio-photos --headless-golden /tmp/folio-dark.png --dark
./result/bin/folio-photos
```

#### Desktop Keyboard Shortcuts
| Key | Action |
| :--- | :--- |
| `Ctrl+Shift+B` / `Ctrl+B` | Toggle Focus Mode (hide/show translucent sidebar) |
| `Cmd/Ctrl+K` | Open Command Palette |
| `Left` / `Right` or `h` / `l` | Navigate photos (with neighbor prefetch) |
| `f` / `Space` | Toggle Favorite (pins locally in Favorites Vault) |
| `[` / `]` | Non-destructive 90° CCW / CW rotate |
| `Shift+C` | Interactive rule-of-thirds crop (`Enter` save, `r` reset) |
| `i` | Toggle EXIF, Fujifilm Recipe & B2 provenance drawer |
| `Ctrl+C` | Copy materialized edited JPEG to Wayland clipboard |
| `+` / `-` / `0` / `Ctrl+Scroll` | Zoom in / out / reset |
| `t` | Toggle Orb Obsidian Dark / Warm Paper Light |

### 6. Build the Native Android App (Razr 60 Ultra)
```bash
# Optional: cross-compile native Rust UniFFI library for arm64-v8a
./android/scripts/build-uniffi-android.sh

# Build & install APK
cd android && gradle assembleDebug
```

## The Verity Lean Stack

`folio-photos` is part of **[The Verity Lean Stack](https://veritylabs.dev/tools)** — an open-source Lean 4 toolchain, runtime, compiler, and verified application ecosystem:

### Core Toolchain & Runtimes

| Repository | Role |
| --- | --- |
| [`Th0rgal/turbo-lean`](https://github.com/Th0rgal/turbo-lean) | Content-addressed incremental Lean 4 build DAG engine, rolling GitHub Release CAS sync (`turbo-lean cache pull` / `push`), shared-RAM CoW Zygote MCP workers, sandboxed `pr-verify` / `ci-verify` with `[verify] protected_paths`, and `audit-spec --proved-runs` / `spec-card` / CPU `fast-check` |
| [`Th0rgal/lean-native`](https://github.com/Th0rgal/lean-native) | Standalone formally verified optimizing compiler backend (`Lean.Compiler.LCNF` → `LNIR0` → `LLVMAst`, `--backend=lnir\|lake-llvm\|hybrid`, offline `lean-native optimize` with `@[csimp]` certs, plus opt-in Metal/CUDA/TPU/MCU targets) |
| [`Th0rgal/lean-sys`](https://github.com/Th0rgal/lean-sys) | Standalone `0 import Lean`, `libleanrt.a`-only verified systems & wire runtime (crash-atomic WAL/CAS/LSM storage, `ShmRing` IPC, zero-copy JSON/JSON-RPC 2.0, HTTP/1.1 Keep-Alive, Landlock sandboxing, and unboxed C-ABI safety gates) |
| [`Th0rgal/lean-ui`](https://github.com/Th0rgal/lean-ui) | Pure Lean 4 GPU-accelerated native UI engine (Wayland, Vulkan 1.3 SDF pipeline, HarfBuzz/FreeType) with `233/233` kernel-checked layout, damage, focus, glyph-atlas, and Shared Verified Widget Kit specifications |

### Verified Compilers, Platforms & Applications

| Repository | Role |
| --- | --- |
| [`Th0rgal/orb`](https://github.com/Th0rgal/orb) | Multi-agent orchestration platform (`OrbCore`, `OrbNode`, `OrbLocald`) backed by a formal Lean 4 decision kernel (`Orb/Kernel.lean`), native desktop shell, and Jetpack Compose Android client |
| [`lfglabs-dev/verity`](https://github.com/lfglabs-dev/verity) | Formally verified EVM smart-contract compiler and embedded DSL in Lean 4 with Solidity import and differential validation |
| [`Th0rgal/lean-ffmpeg`](https://github.com/Th0rgal/lean-ffmpeg) | Standalone in-process Lean 4 multimedia engine (`lffmpeg` / `LeanAV`) with formally verified demuxing, decoding, filters, and muxing |
| [`Th0rgal/folio-photos`](https://github.com/Th0rgal/folio-photos) *(this repo)* + [`Th0rgal/fuji-bridge`](https://github.com/Th0rgal/fuji-bridge) | Sovereign local-first photo library and Fujifilm X-series camera bridge built on `lean-sys`, `lean-ui` desktop shells, and Jetpack Compose Android clients |
| [`Th0rgal/scribe`](https://github.com/Th0rgal/scribe) | Local-first Markdown, LaTeX, and multi-speaker voice notes app with hybrid Lean 4 / `lean-ui` desktop chrome (`ScribeDesktop`), `scribe-locald`, and Android client |
| [`lfglabs-dev/lean-silicon`](https://github.com/lfglabs-dev/lean-silicon) | Traceable Lean 4-to-RTL hardware assurance chain for a physical scalar coprocessor for `leanVM-b` (`LSC-1` and Tiny Tapeout SKY130 `LSC-1µ`) |

<!-- thin-repo-kit:contributing -->
## Contributing

Pull requests are mechanically triaged into `tier:docs-only`, `tier:mechanical-only` (fast-tracked), and `tier:spec-or-tcb-delta` (30-second Spec Brief + `CODEOWNERS` review):

```bash
turbo-lean cache pull --project-dir desktop && turbo-lean pr-verify --project-dir desktop
```

See [**`CONTRIBUTING.md`**](CONTRIBUTING.md) for the PR lanes & rules, and [**`ROADMAP.md`**](ROADMAP.md) for active tracks to avoid overlapping and self-contained targets ready to grab.
