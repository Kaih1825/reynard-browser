#!/bin/bash
# Official 0.25.1 app + our main binary, strings, shortcuts and extension patch.
# usage: package.sh <Reynard.app from a device archive> <repo with apply.py> <out.ipa>
set -euo pipefail
S=$(cd "$(dirname "$0")/.." && pwd)
BUILT="${1:?}"; REPO="${2:?}"; OUT="${3:?}"
[ -e "$OUT" ] && { echo "refusing to overwrite $OUT"; exit 1; }
W=$(mktemp -d)
mkdir -p "$W/Payload"
cp -R "$S/ipa/Payload/Reynard.app" "$W/Payload/"
A="$W/Payload/Reynard.app"
rm -f "$A/Frameworks/CellularJIT.dylib"
cp "$BUILT/Reynard" "$A/Reynard"
for d in "$BUILT"/*.lproj; do
  l=$(basename "$d"); mkdir -p "$A/$l"
  for f in Localizable InfoPlist; do
    if [ -f "$d/$f.strings" ]; then cp "$d/$f.strings" "$A/$l/"; fi
  done
done
cp "$BUILT"/Reynard*.shortcut "$A/"
# Our GeckoView wrapper (the engine inside its Frameworks stays official). The
# build must use NOSTUB=1 and Reynard-device.xcconfig, or it ships test stubs.
cp "$BUILT/Frameworks/GeckoView.framework/GeckoView" "$A/Frameworks/GeckoView.framework/GeckoView"
plutil -replace NSFaceIDUsageDescription -string "$(plutil -extract NSFaceIDUsageDescription raw "$BUILT/Info.plist")" "$A/Info.plist"
python3 -I "$REPO/tools/addon-windows/apply.py" "$A/Frameworks/GeckoView.framework"
# "以 Reynard 開啟" in the share sheet's action list.
python3 -I "$S/scripts/add-action.py" "$A"
(cd "$W" && zip -qry "$OUT" Payload)
rm -rf "$W"
ls -lh "$OUT"
