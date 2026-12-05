"""Verify the signed helper using macOS AEA, then compare every action."""
from pathlib import Path
import json
import plistlib
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SHORTCUT_DIR = ROOT / ".github/recovery"


def normalize_references(value):
    if isinstance(value, list):
        return [normalize_references(item) for item in value]
    if isinstance(value, dict):
        return {key: normalize_references(item) for key, item in value.items()
                if key not in ("OutputName", "OutputUUID")}
    return value


def verify_text_parameters(shortcut):
    """Match the independent compiler fixture, including iOS variable coercions."""
    fixture = ROOT / ".github/tests/fixtures/shortcut_parameter_schema.json"
    schema = json.loads(fixture.read_text(encoding="utf-8"))["parameters"]
    for action in shortcut["WFWorkflowActions"]:
        parameters = action["WFWorkflowActionParameters"]
        identifier = action["WFWorkflowActionIdentifier"]
        if identifier == "is.workflow.actions.conditional" and parameters["WFControlFlowMode"] == 0:
            expected = dict(schema["text_condition"], WFCondition=parameters["WFCondition"],
                            WFConditionalActionString=parameters["WFConditionalActionString"])
            selected = {key: parameters[key] for key in expected}
            assert normalize_references(selected) == expected, "Dictionary comparison must explicitly use Text"
        url = parameters.get("WFURLActionURL")
        if isinstance(url, list) and len(url) == 1:
            url = url[0]
        if identifier == "is.workflow.actions.url" and isinstance(url, dict):
            actual = normalize_references(url)
            expected = schema["text_reference"]
            assert actual["WFSerializationType"] == expected["WFSerializationType"]
            assert actual["Value"]["attachmentsByRange"] == expected["Value"]["attachmentsByRange"], "Callback URL must use Text"


def parameter_shape(value, key=None):
    if isinstance(value, list):
        return [parameter_shape(item) for item in value]
    if isinstance(value, dict):
        return {k: parameter_shape(v, k) for k, v in value.items()
                if k not in ("OutputName", "OutputUUID", "UUID", "CustomOutputName", "GroupingIdentifier")}
    if key in ("Type", "WFSerializationType", "CoercionItemClass", "VariableName"):
        return value
    return type(value).__name__


def verify_action_parameters(shortcut):
    """Reject wrong field names and token shapes using independently compiled actions."""
    fixture = ROOT / ".github/tests/fixtures/network_action_schema.json"
    reference = json.loads(fixture.read_text(encoding="utf-8"))["actions"]
    for action in shortcut["WFWorkflowActions"]:
        name = action["WFWorkflowActionIdentifier"]
        parameters = dict(action["WFWorkflowActionParameters"])
        if name == "is.workflow.actions.comment":
            assert isinstance(parameters["WFCommentActionText"], str)
            continue
        if name.endswith(("airplanemode.set", "wifi.set", "cellulardata.set")):
            assert parameters.pop("WFOperation", "Set") == "Set"
        candidates = [parameter_shape(item["WFWorkflowActionParameters"]) for item in reference
                      if item["WFWorkflowActionIdentifier"] == name]
        assert parameter_shape(parameters) in candidates, "Nonstandard action parameters: " + name
    verify_text_parameters(shortcut)


class NetworkShortcutFileTests(unittest.TestCase):
    def test_dictionary_text_parameters_match_independent_schema(self):
        data = plistlib.loads((SHORTCUT_DIR / "NetworkAssistant.plist").read_bytes())
        verify_text_parameters(data)

    def test_every_action_uses_independent_parameter_schema(self):
        data = plistlib.loads((SHORTCUT_DIR / "NetworkAssistant.plist").read_bytes())
        verify_action_parameters(data)

    def test_get_url_contents_has_explicit_url_input(self):
        schema = json.loads((ROOT / ".github/tests/fixtures/network_action_schema.json").read_text(encoding="utf-8"))
        expected = next(item["WFWorkflowActionParameters"] for item in schema["actions"]
                        if item["WFWorkflowActionIdentifier"] == "is.workflow.actions.downloadurl")
        data = plistlib.loads((SHORTCUT_DIR / "NetworkAssistant.plist").read_bytes())
        requests = [item["WFWorkflowActionParameters"] for item in data["WFWorkflowActions"]
                    if item["WFWorkflowActionIdentifier"] == "is.workflow.actions.downloadurl"]
        self.assertEqual(len(requests), 5)
        for parameters in requests:
            self.assertNotIn("WFInput", parameters, "Get Contents of URL reads WFURL, not WFInput")
            self.assertEqual(normalize_references({key: parameters[key] for key in expected}), expected)

    @unittest.skipUnless(sys.platform == "darwin" and shutil.which("aea") and shutil.which("aa"), "Apple Archive tools required")
    def test_signed_shortcut_matches_reviewed_actions(self):
        source = SHORTCUT_DIR / "NetworkAssistant.shortcut"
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
            output = ROOT / "build/network-assistant-inspection.plist"
            output.parent.mkdir(parents=True, exist_ok=True)
            output.write_bytes(plistlib.dumps(actual))
            verify_action_parameters(actual)
            expected = plistlib.loads((SHORTCUT_DIR / "NetworkAssistant.plist").read_bytes())
            # Apple's signer derives the import name from the file, and writes
            # these non-action metadata defaults. Every action remains exact.
            expected.pop("WFWorkflowName")
            expected.update(WFWorkflowClientVersion="1505.3", WFQuickActionSurfaces=[],
                            WFWorkflowHasOutputFallback=False, WFWorkflowOutputContentItemClasses=[])
            if actual != expected:
                for key in sorted(actual.keys() | expected.keys()):
                    if actual.get(key) != expected.get(key):
                        print("Changed signed field:", key, repr(actual.get(key)) if key != "WFWorkflowActions" else "action list", flush=True)
            self.assertEqual(actual, expected, "The signing service changed the helper contents")


if __name__ == "__main__":
    unittest.main()
