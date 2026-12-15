"""Assemble an unsigned Release IPA. No provisioning material is needed here."""
import hashlib
from pathlib import Path
import plistlib
import stat
import struct
import sys
from zipfile import ZipFile, ZIP_DEFLATED


def require(ok, message):
    if not ok:
        raise ValueError(message)


def verify(ipa):
    with ZipFile(ipa) as package:
        prefix = "Payload/VoiceShiftLab.app/"
        require(not package.testzip(), "CRC failure")
        for name in package.namelist():
            require(name.startswith(prefix) and ".." not in Path(name).parts, name)
            require(not name.endswith((".mobileprovision", ".p12", ".pem", ".key")), name)
        info = plistlib.loads(package.read(prefix + "Info.plist"))
        require(info["CFBundleSupportedPlatforms"] == ["iPhoneOS"], "expected iPhoneOS")
        require(info["MinimumOSVersion"] == "18.2", "unexpected deployment target")
        require(info["CFBundleIdentifier"] == "com.rongchang606.VoiceShiftLab", "unexpected app")
        for key in ["NSCameraUsageDescription", "NSMicrophoneUsageDescription",
                    "NSMicrophoneInjectionUsageDescription", "NSLocalNetworkUsageDescription"]:
            require(info.get(key), key)
        require("audio" in info["UIBackgroundModes"], "background audio")
        require(any(n.startswith(prefix+"Tone.mlmodelc/") for n in package.namelist()), "Core ML")
        exe = prefix + info["CFBundleExecutable"]
        require((package.getinfo(exe).external_attr >> 16) & stat.S_IXUSR, "executable bit")
        binary = package.read(exe)
        magic, cpu, _, kind, count = struct.unpack_from("<5I", binary)
        require((magic, cpu, kind) == (0xfeedfacf, 0x0100000c, 2), "expected arm64 Mach-O executable")
        offset, platforms = 32, []
        for _ in range(count):
            cmd, size = struct.unpack_from("<II", binary, offset)
            if cmd == 0x32:  # LC_BUILD_VERSION
                platforms.append(struct.unpack_from("<I", binary, offset + 8)[0])
            offset += size
        require(platforms == [2], "expected device platform, not Simulator")
        print(info["CFBundleShortVersionString"], "arm64 iPhoneOS", info["MinimumOSVersion"])
    print(hashlib.sha256(Path(ipa).read_bytes()).hexdigest(), ipa)


def build(app, dest):
    require(app.is_dir() and app.name == "VoiceShiftLab.app", "missing app")
    with ZipFile(dest, "w", ZIP_DEFLATED) as package:
        for item in sorted(app.rglob("*")):
            require(not item.is_symlink(), "unexpected symlink")
            if item.is_file() and "_CodeSignature" not in item.parts:
                package.write(item, "Payload/" + item.relative_to(app.parent).as_posix())
    verify(dest)


if __name__ == "__main__":
    if len(sys.argv) == 2:
        verify(sys.argv[1])
    else:
        build(Path(sys.argv[1]), sys.argv[2])
