#!/bin/bash
# IPA from an app built against our own engine (Reynard-engine.xcconfig).
# usage: package-engine.sh <Reynard.app from the archive> <repo with apply.py> <out.ipa>
# REYNARD_JS_JIT=1 keeps JavaScript acceleration on.
set -euo pipefail
S=$(cd "$(dirname "$0")/.." && pwd)
BUILT="${1:?}"; REPO="${2:?}"; OUT="${3:?}"
[ -e "$OUT" ] && { echo "refusing to overwrite $OUT"; exit 1; }
W=$(mktemp -d)
mkdir -p "$W/Payload"
cp -R "$BUILT" "$W/Payload/Reynard.app"
A="$W/Payload/Reynard.app"
python3 -I "$REPO/tools/addon-windows/apply.py" "$A/Frameworks/GeckoView.framework"
python3 -I "$S/scripts/add-action.py" "$A"
(cd "$W" && zip -qry "$OUT" Payload)
rm -rf "$W"
ls -lh "$OUT"
