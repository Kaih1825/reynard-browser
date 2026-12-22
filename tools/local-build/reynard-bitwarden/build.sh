#!/bin/bash
# Builds the bridge and copies it where the Xcode project links it from.
# Needs build-support/sdk-internal (bitwarden/sdk-internal at 06eae67).
# usage: build.sh [app worktree, default app-exp]
set -e
here=$(cd "$(dirname "$0")" && pwd)
export CARGO_TARGET_DIR="$here/../sdk-target"
cd "$here"
cargo +stable build --release --locked --target aarch64-apple-ios
dest="$here/../../${1:-app-exp}/browser/ReynardBitwarden"
mkdir -p "$dest"
cp "$CARGO_TARGET_DIR/aarch64-apple-ios/release/libreynard_bitwarden.a" "$dest/"
