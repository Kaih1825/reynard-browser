#!/bin/bash
# usage: build.sh sim|dev   (XC=<xcconfig> OUT=<suffix> for other branches)
# usage: build.sh sim|dev   (run from app-0.25.1); leaves binary at $S/Reynard.<variant>
S=$(cd "$(dirname "$0")" && pwd)/build-support; V=$1
J=browser/Reynard/JIT/JITController.swift; B=browser/Reynard/ThirdParty/BlurUIKit/UIKit/VariableBlurView.swift
cp $J $S/JITController.orig
restore() { cp $S/JITController.orig $J; git checkout -q -- browser/GeckoView browser/Reynard/ThirdParty/BlurUIKit browser/Scripts/AddGecko.sh; }
trap restore EXIT
python3 -I - "$V" $J $B <<'PY'
import sys,re
v,j,b=sys.argv[1:]
s=open(b).read(); i=s.index("// MARK: Objective-C"); open(b,"w").write(s[:i])
if v=="sim":
    s=open(j).read(); a="func childProcessDidStart(pid: Int32, processType: String) {\n"; assert a in s
    open(j,"w").write(s.replace(a,a+"        ReportJITStatusForChild(pid, true, newJITRuntimeInfo()); return\n"))
PY
for f in browser/GeckoView/Runtime/GeckoRuntimeBridge.mm browser/GeckoView/Support/WebRequestErrorBridge.mm; do ls $f >/dev/null || exit 1; done
[ -n "${NOSTUB:-}" ] || printf '#import "GeckoRuntimeBridge.h"\n@implementation GeckoRuntimeBridge\n+ (NSString *)version { return @"%s"; }\n@end\n' "$(sed -n 's/^Milestone=//p' "$S"/ipa/Payload/Reynard.app/Frameworks/GeckoView.framework/Frameworks/platform.ini)" > browser/GeckoView/Runtime/GeckoRuntimeBridge.mm
[ -n "${NOSTUB:-}" ] || printf '#import "WebRequestErrorBridge.h"\n@implementation WebRequestErrorBridge\n+ (NSString *)loadErrorNameForCode:(uint32_t)code errorClass:(NSInteger)errorClass { return @""; }\n@end\n' > browser/GeckoView/Support/WebRequestErrorBridge.mm
# default theme comes from the official app, so the Firefox source is never touched
sed -i '' "s#^DEFAULT_THEME_SRC=.*#DEFAULT_THEME_SRC=$S/ipa/Payload/Reynard.app/Frameworks/GeckoView.framework/Frameworks/default-theme#" browser/Scripts/AddGecko.sh
xcodebuild archive -scheme Reynard -archivePath $S/build/$V${OUT:-}.xcarchive -derivedDataPath $S/build/dd${OUT:-} -project browser/Reynard.xcodeproj -sdk iphoneos -arch arm64 -configuration Release -xcconfig ${XC:-$S/Reynard.xcconfig} CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" PROVISIONING_PROFILE_SPECIFIER="" > $S/build.$V${OUT:-}.log 2>&1
rc=$?; echo exit $rc; grep -E "error:|\*\* ARCHIVE" $S/build.$V${OUT:-}.log | sort -u | cut -c1-250 | head
[ $rc = 0 ] && cp $S/build/$V${OUT:-}.xcarchive/Products/Applications/Reynard.app/Reynard $S/Reynard.$V${OUT:-}
exit $rc
