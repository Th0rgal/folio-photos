#!/usr/bin/env bash
set -euo pipefail

# Cross-compile `folio-ffi` for arm64-v8a (Motorola Razr 60 Ultra) and regenerate Kotlin UniFFI bindings.
# Requires: cargo-ndk (`cargo install cargo-ndk`), rustup target `aarch64-linux-android`, Android NDK.
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

echo "[1/3] Building host libfolio_ffi for uniffi-bindgen metadata..."
cargo build -p folio-ffi

echo "[2/3] Generating Kotlin UniFFI bindings..."
cargo run -p folio-ffi --bin uniffi-bindgen -- generate \
  --library target/debug/libfolio_ffi.so \
  --language kotlin \
  --out-dir android/app/src/main/java

echo "[3/3] Cross-compiling libfolio_ffi.so for arm64-v8a..."
cargo ndk -t arm64-v8a -o android/app/src/main/jniLibs build -p folio-ffi --release

echo "Done: android/app/src/main/jniLibs/arm64-v8a/libfolio_ffi.so"
