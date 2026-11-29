#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
export FOLIO_SOCKET="${FOLIO_SOCKET:-$RUNTIME_DIR/folio-photosd.sock}"
export FOLIO_PHOTOS_CLI="${FOLIO_PHOTOS_CLI:-$ROOT_DIR/target/debug/folio-photos-cli}"

if [[ ! -S "$FOLIO_SOCKET" ]]; then
  nohup "$ROOT_DIR/target/debug/folio-photosd" daemon --socket "$FOLIO_SOCKET" \
    >"$RUNTIME_DIR/folio-photosd.log" 2>&1 &
  for _ in $(seq 1 40); do
    [[ -S "$FOLIO_SOCKET" ]] && break
    sleep 0.05
  done
fi

exec "$ROOT_DIR/desktop/.lake/build/bin/folio-photos-desktop" "$@"
