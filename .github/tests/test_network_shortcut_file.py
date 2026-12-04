"""Verify the signed helper using macOS AEA, then compare every action."""
from pathlib import Path
import plistlib
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


class NetworkShortcutFileTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin" and shutil.which("aea") and shutil.which("aa"), "Apple Archive tools required")
    def test_signed_shortcut_matches_reviewed_actions(self):
        source = ROOT / ".github/recovery/NetworkAssistant.shortcut"
        data = source.read_bytes()
        self.assertTrue(data.startswith(b"AEA1"))
        length = struct.unpack("<I", data[8:12])[0]
        certificate = plistlib.loads(data[12:12 + length])["SigningCertificateChain"][0]
        with tempfile.TemporaryDirectory(prefix="network-shortcut-signature-") as name:
            root = Path(name)
            cert = root / "leaf.der"
            cert.write_bytes(certificate)
            public = subprocess.check_output(["openssl", "x509", "-inform", "DER", "-in", str(cert), "-pubkey", "-noout"], timeout=20)
            key = subprocess.run(["openssl", "pkey", "-pubin", "-outform", "DER"], input=public, capture_output=True, check=True, timeout=20).stdout
            self.assertIn(bytes.fromhex("06082a8648ce3d030107"), key)
            self.assertEqual(key[-65], 4)
            (root / "public.pem").write_bytes(public)
            subprocess.run(["aea", "decrypt", "-i", str(source), "-o", str(root / "payload.aar"), "-sign-pub", str(root / "public.pem")], check=True, timeout=30)
            extracted = root / "extracted"
            extracted.mkdir()
            subprocess.run(["aa", "extract", "-i", str(root / "payload.aar"), "-d", str(extracted)], check=True, timeout=30)
            actual = plistlib.loads((extracted / "Shortcut.wflow").read_bytes())
            expected = plistlib.loads((ROOT / ".github/recovery/NetworkAssistant.plist").read_bytes())
            # Apple's signer derives the import name from the file, and writes
            # these non-action metadata defaults. Every action remains exact.
            expected.pop("WFWorkflowName")
            expected.update(WFWorkflowClientVersion="1505.3", WFQuickActionSurfaces=[],
                            WFWorkflowHasOutputFallback=False, WFWorkflowOutputContentItemClasses=[])
            if actual != expected:
                output = ROOT / "build/network-assistant-inspection.plist"
                output.parent.mkdir(parents=True, exist_ok=True)
                output.write_bytes(plistlib.dumps(actual))
                for key in sorted(actual.keys() | expected.keys()):
                    if actual.get(key) != expected.get(key):
                        print("Changed signed field:", key, repr(actual.get(key)) if key != "WFWorkflowActions" else "action list", flush=True)
            self.assertEqual(actual, expected, "The signing service changed the helper contents")


if __name__ == "__main__":
    unittest.main()
