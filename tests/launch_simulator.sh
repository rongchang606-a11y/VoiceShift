#!/bin/bash
set -euo pipefail
# Prefer iOS 18 for the minimum-version compatibility check. Boot during compilation.
if [[ "$1" == "--boot" ]]; then
    device=$(xcrun simctl list devices available -j | python3 -c '
import json,sys
options=[]
for runtime, devices in json.load(sys.stdin)["devices"].items():
    if ".iOS-" not in runtime:
        continue
    version=tuple(map(int, runtime.split(".iOS-")[1].split("-")))
    for d in devices:
        if d["name"].startswith("iPhone") and version >= (18,2):
            options.append((version, len(d["name"]), d["name"], d["udid"]))
print(min(options)[-1])
')
    echo "SIM_DEVICE=$device" >> "$GITHUB_ENV"
    xcrun simctl boot "$device"
    exit 0
fi
app="$1"
bundle=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")
xcrun simctl bootstatus "$SIM_DEVICE"
xcrun simctl install "$SIM_DEVICE" "$app"
xcrun simctl launch "$SIM_DEVICE" "$bundle"
sleep 12
xcrun simctl spawn "$SIM_DEVICE" launchctl list | awk -v id="$bundle" 'index($3,id) && $1+0>0 {found=1} END{exit !found}'
xcrun simctl io "$SIM_DEVICE" screenshot "$RUNNER_TEMP/VoiceShiftLab.png"
