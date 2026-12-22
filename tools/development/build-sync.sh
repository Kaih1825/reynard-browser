#!/bin/zsh
# Downloads Mozilla's prebuilt Rust components (the version firefox-ios pins) and
# compiles the few Swift bindings Reynard uses into browser/MozillaSync/.
# No Glean: none of Mozilla's telemetry code is compiled in.
set -euo pipefail

ROOT="${0:A:h:h:h}"
OUT="$ROOT/browser/MozillaSync"
VERSION="164.20261220050152"
CHECKSUM="f14874c3ddca22a230bf3f4890fad8f0db252831acbe98a5516d780ab02ce1ea"
FIREFOX_IOS_COMMIT="1cf1a16"
URL="https://firefox-ci-tc.services.mozilla.com/api/index/v1/task/project.application-services.v2.swift.$VERSION/artifacts/public/build/MozillaRustComponents.xcframework.zip"

WORK="${1:-$(mktemp -d)}"
mkdir -p "$WORK" "$OUT"
[[ -f "$WORK/dl/MozillaRustComponents.xcframework.zip" ]] || { mkdir -p "$WORK/dl"; curl -sSfL -o "$WORK/dl/MozillaRustComponents.xcframework.zip" "$URL"; }
echo "$CHECKSUM  $WORK/dl/MozillaRustComponents.xcframework.zip" | shasum -a 256 -c -
unzip -q -o "$WORK/dl/MozillaRustComponents.xcframework.zip" -d "$WORK/xc"
if [[ ! -d "$WORK/repo" ]]; then
  git clone -q --filter=blob:none --sparse https://github.com/mozilla-mobile/firefox-ios.git "$WORK/repo"
  git -C "$WORK/repo" sparse-checkout set MozillaRustComponents
  git -C "$WORK/repo" checkout -q "$FIREFOX_IOS_COMMIT"
fi

FRAMEWORKS="$WORK/xc/MozillaRustComponents.xcframework/ios-arm64"
SRC="$WORK/repo/MozillaRustComponents/Sources/MozillaRustComponentsWrapper"
sources=($SRC/Generated/{fxa_client,places,tabs,logins,sync15,syncmanager,errorsupport,interrupt_support,init_rust_components,viaduct,viaduct_backend_rust,rust_log_forwarder,db_crypto,tracing,remote_settings}.swift $SRC/Places/*.swift $SRC/Viaduct/*.swift)

rm -rf "$OUT"/*(N)
xcrun --sdk iphoneos swiftc -target arm64-apple-ios13.0 -sdk "$(xcrun --sdk iphoneos --show-sdk-path)" \
  -swift-version 5 -O -whole-module-optimization -module-name MozillaSync -F "$FRAMEWORKS" -emit-library -static -emit-module \
  -emit-module-path "$OUT/MozillaSync.swiftmodule" -o "$OUT/libMozillaSync.a" $sources
cp -R "$FRAMEWORKS/MozillaRustComponents.framework" "$OUT/"

# The components call into Glean (Mozilla telemetry), which is not linked. Provide
# no-op versions so they neither crash nor record anything.
mkdir -p "$WORK/glean"
(cd "$WORK/glean" && ar x "$FRAMEWORKS/MozillaRustComponents.framework/MozillaRustComponents" \
  $(ar t "$FRAMEWORKS/MozillaRustComponents.framework/MozillaRustComponents" | grep '^glean_sym.*cgu\.00\.'))
CONTRACT=$(grep -ho 'bindings_contract_version = [0-9]*' "$SRC/Generated/init_rust_components.swift" | awk '{print $3}')
python3 -I "$ROOT/tools/development/glean-stubs.py" "$WORK"/glean/glean_sym*.o "$CONTRACT" "$WORK/glean/stubs.c"
xcrun --sdk iphoneos clang -target arm64-apple-ios13.0 -Os -c "$WORK/glean/stubs.c" -o "$OUT/GleanStubs.o"
