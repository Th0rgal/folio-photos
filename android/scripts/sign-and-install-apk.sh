#!/usr/bin/env bash
set -euo pipefail

# Build Folio Photos APK, optionally sign with local keystore, and optionally install via adb.
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR/android"

BUILD_TYPE="${FOLIO_BUILD_TYPE:-release}"
GRADLE_BIN="${GRADLE_BIN:-gradle}"
GRADLE_ARGS=()

# Auto-enable qemu-x86_64 aapt2 override on aarch64 NixOS hosts with 16KB pages
if [[ "$(uname -m)" == "aarch64" && -z "${ANDROID_AAPT2_OVERRIDE:-}" ]]; then
  if [[ -x "/tmp/aapt2-dir/aapt2" ]]; then
    GRADLE_ARGS+=("-Pandroid.aapt2FromMavenOverride=/tmp/aapt2-dir/aapt2")
  fi
elif [[ -n "${ANDROID_AAPT2_OVERRIDE:-}" ]]; then
  GRADLE_ARGS+=("-Pandroid.aapt2FromMavenOverride=$ANDROID_AAPT2_OVERRIDE")
fi

if [[ "$BUILD_TYPE" == "debug" ]]; then
  "$GRADLE_BIN" assembleDebug "${GRADLE_ARGS[@]}"
  APK_OUT="app/build/outputs/apk/debug/app-debug.apk"
  echo "Built debug APK: $APK_OUT"
else
  "$GRADLE_BIN" assembleRelease "${GRADLE_ARGS[@]}"
  APK_IN="app/build/outputs/apk/release/app-release-unsigned.apk"
  APK_OUT="app/build/outputs/apk/release/folio-photos-arm64.apk"

  if [[ -n "${FOLIO_ANDROID_KEYSTORE:-}" ]]; then
    apksigner sign \
      --ks "$FOLIO_ANDROID_KEYSTORE" \
      --ks-key-alias "${FOLIO_ANDROID_KEY_ALIAS:-folio-photos}" \
      --out "$APK_OUT" \
      "$APK_IN"
    echo "Signed APK: $APK_OUT"
  else
    APK_OUT="$APK_IN"
    echo "Built unsigned APK: $APK_IN (set FOLIO_ANDROID_KEYSTORE to sign)"
  fi
fi

if [[ "${1:-}" == "--install" ]]; then
  adb install -r "$APK_OUT"
fi
