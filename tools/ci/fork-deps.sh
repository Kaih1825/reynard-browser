#!/bin/bash
# The two libraries this fork links that upstream does not: Firefox Sync and the
# Bitwarden Face ID bridge.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
SDK_REVISION="06eae67"

"$ROOT/tools/development/build-sync.sh"

SDK="$ROOT/tools/local-build/sdk-internal"
if [ ! -d "$SDK" ]; then
  git clone -q --filter=blob:none https://github.com/bitwarden/sdk-internal "$SDK"
  git -C "$SDK" checkout -q "$SDK_REVISION"
fi
cd "$ROOT/tools/local-build/reynard-bitwarden"
export CARGO_TARGET_DIR="$ROOT/tools/local-build/sdk-target"
cargo +stable build --release --locked --target aarch64-apple-ios
mkdir -p "$ROOT/browser/ReynardBitwarden"
cp "$CARGO_TARGET_DIR/aarch64-apple-ios/release/libreynard_bitwarden.a" "$ROOT/browser/ReynardBitwarden/"
