#!/bin/bash
# Puts the freshly built Reynard.sim binary into the simulator app and installs it (keeps app data).
B=$(cd "$(dirname "$0")/.." && pwd); D=${SIM_UDID:-booted}
vtool -set-build-version 7 ${MINOS:-14.0} 26.0 -replace -output $B/sim/Reynard.app/Reynard $B/Reynard.sim${OUT:-} || exit 1
codesign -f -s - $B/sim/Reynard.app || exit 1
xcrun simctl terminate $D com.minh-ton.Reynard 2>/dev/null
xcrun simctl install $D $B/sim/Reynard.app && xcrun simctl launch $D com.minh-ton.Reynard
