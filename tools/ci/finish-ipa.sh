#!/bin/bash
# Adds what is patched into the built app as plain files: see tools/addon-windows.
# usage: finish-ipa.sh <ipa, rewritten in place>
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
IPA="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
W="$(mktemp -d)"
unzip -q "$IPA" -d "$W"
APP="$W/Payload/Reynard.app"
# The engine is built from source with the JIT crash fix, so JavaScript stays accelerated.
REYNARD_JS_JIT=1 python3 -I "$ROOT/tools/addon-windows/apply.py" "$APP/Frameworks/GeckoView.framework"
python3 -I "$ROOT/tools/ci/add-action.py" "$APP"
rm "$IPA"
(cd "$W" && zip -qry "$IPA" Payload)
rm -rf "$W"
ls -lh "$IPA"
