<!-- active-globs: none -->
# `folio-photos` Roadmap & Non-Overlapping Contribution Targets

_Layer 3 — Sovereign Local-First Photo Library (`lean-ui` Desktop + Android)_

This file maps **what is actively in flight** (so contributors do not collide with ongoing waves) and **self-contained targets that are safe to grab right now** via the fast-tracked `tier:mechanical-only` PR lane (see [`CONTRIBUTING.md`](CONTRIBUTING.md)).

---

## 1. Active Tracks (In-Flight — Avoid Overlapping Here)

_None currently locked — all targets below are open._

---

## 2. Open & Safe-to-Grab Contribution Targets (`tier:mechanical-only`)

These targets sit outside `[verify] protected_paths` in [`turbo-lean.toml`](turbo-lean.toml), so clean PRs get instant mechanical verification and fast-track review/merge:

| Target | Scope (Outside Protected Paths) | Local Verification | Win Metric |
| :--- | :--- | :--- | :--- |
| **EXIF, Fujifilm MakerNote & XMP sidecar parser vectors** | `crates/**`, `tests/**` | `turbo-lean --project-dir desktop pr-verify` | Lossless metadata roundtrips across RAF, CR3, DNG, and JPEG |
| **Desktop gallery virtual-grid & lightbox keyboard polish** | `desktop/FolioDesktop/**` *(outside `Spec.lean` & `*Icon*`)* | `turbo-lean --project-dir desktop pr-verify` | Zero layout jumps & smooth 120 Hz navigation (`0 sorryAx`) |
| **Android Jetpack Compose gallery & B2 sync retry ergonomics** | `android/**` *(outside `*icon*`)* | `./gradlew testDebugUnitTest` | Desktop/Android UX parity |

### Claim Hygiene (No Permanent Locks)

- Comment on an existing issue (or open a short issue) linking your branch when starting a target.
- **Claims expire automatically after 7 days** without an open draft or ready PR so tasks never stay permanently locked.
