import plistlib
import unittest
from pathlib import Path
import xml.etree.ElementTree as ET


class Project(unittest.TestCase):
    def test_metadata(self):
        root = Path("ios/VoiceShiftLab")
        info = plistlib.loads((root / "Info.plist").read_bytes())
        for k in (
            "NSCameraUsageDescription",
            "NSMicrophoneUsageDescription",
            "NSMicrophoneInjectionUsageDescription",
            "NSLocalNetworkUsageDescription",
        ):
            self.assertTrue(info[k])
        self.assertIn("audio", info["UIBackgroundModes"])
        proj = root.with_suffix(".xcodeproj")
        scheme = ET.parse(proj / "xcshareddata/xcschemes/VoiceShiftLab.xcscheme")
        pbx = (proj / "project.pbxproj").read_text()
        for item in scheme.iter("BuildableReference"):
            self.assertIn(item.attrib["BlueprintIdentifier"], pbx)
            self.assertEqual(item.attrib["BlueprintName"], root.name)
        for swift in root.glob("*.swift"):
            self.assertIn(swift.name + " in Sources", pbx)
        self.assertIn("IPHONEOS_DEPLOYMENT_TARGET = 18.2;", pbx)
        self.assertIn("Tone.mlmodel in Sources", pbx)
        self.assertTrue((root / "Tone.mlmodel").is_file())
