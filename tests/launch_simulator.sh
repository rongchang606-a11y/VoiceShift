#!/bin/bash
set -euo pipefail
# Pick the newest installed iOS runtime, without assuming a particular Xcode image.
device=$(xcrun simctl list devices available -j | python3 -c '
import json,sys
options=[]
for runtime, devices in json.load(sys.stdin)["devices"].items():
    if ".iOS-" not in runtime:
        continue
    version=tuple(map(int, runtime.split(".iOS-")[1].split("-")))
    for d in devices:
        if d["name"].startswith("iPhone") and version >= (18,2):
            options.append((version, d["name"], d["udid"]))
print(max(options)[-1])
')
app="$1"
bundle=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")
xcrun simctl bootstatus "$device" -b
xcrun simctl install "$device" "$app"
xcrun simctl launch "$device" "$bundle"
sleep 6
xcrun simctl spawn "$device" launchctl list | awk -v id="$bundle" 'index($3,id) && $1+0>0 {found=1} END{exit !found}'
xcrun simctl io "$device" screenshot "$RUNNER_TEMP/VoiceShiftLab.png"
