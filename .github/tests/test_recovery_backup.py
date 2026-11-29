"""Run recovery cache/export operations against real files using the production code."""
from pathlib import Path
import hashlib
import io
import json
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[2]


def write_package(path, files, duplicate=False):
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as archive:
        for name, data in files.items():
            archive.writestr("siboot-local/" + name, data)
        if duplicate:
            archive.writestr("siboot-local/assets/siboot-aarch64", files["assets/siboot-aarch64"])


def fixture_package(build, revision, core, template, entry):
    digest = lambda data: hashlib.sha256(data).hexdigest()
    info = {"CFBundleIdentifier": "com.livecontainer.recovery-test", "CFBundleVersion": build,
            "CFBundleExecutable": "Executable", "LCEmbeddedApps": ["SideStore", "SideInstaller"],
            "LCRecoveryBootstrapSHA256": digest(core), "LCRecoveryFormatVersion": 2}
    if revision is not None:
        info["LCRecoveryPackageRevision"] = revision
    payload = {"Info.plist": plistlib.dumps(info), "Executable": b"binary",
               "Recovery/install.sh": template, "Recovery/install-local.sh": entry}
    for folder in ["Frameworks/SideStoreApp.framework", "Frameworks/SideInstallerApp.framework",
                   "PlugIns/LiveProcess.appex", "PlugIns/SideInstallerLiveActivity.appex"]:
        payload[folder + "/Executable"] = b"binary"
        payload[folder + "/Info.plist"] = plistlib.dumps({"CFBundleExecutable": "Executable"})
    ipa = io.BytesIO()
    with zipfile.ZipFile(ipa, "w", zipfile.ZIP_DEFLATED) as archive:
        for name, data in payload.items():
            archive.writestr("Payload/LiveContainer.app/" + name, data)
    raw = ipa.getvalue()
    script = template.replace(b"__BUILD__", build.encode()).replace(b"__IPA_SHA256__", digest(raw).encode()).replace(b"__CORE_SHA256__", digest(core).encode())
    files = {"install.sh": script, "assets/LiveContainer+SideStore+SideInstaller.ipa": raw, "assets/siboot-aarch64": core}
    files["SHA256SUMS"] = "".join(digest(data) + "  " + name + "\n" for name, data in files.items()).encode()
    files["install-local.sh"] = entry
    return payload, files


def write_bundle(directory, payload):
    for name, data in payload.items():
        file = directory / name
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_bytes(data)


def package_fixtures(directory):
    core = b"verified external siboot binary"
    template = (ROOT / ".github/recovery/install.sh").read_bytes()
    entry = (ROOT / ".github/recovery/install-local.sh").read_bytes()
    cases = [("20261129.101", "20261129.101", "github-current-1", "Fixture.app"),
             ("20261129.102", "20261129.102", "github-newer-1", "Future.app"),
             ("same-build-old", "20261129.101", "github-previous-1", "Previous.app"),
             ("missing-revision", "20261129.101", None, "NoRevision.app")]
    for name, build, revision, bundle in cases:
        payload, files = fixture_package(build, revision, core, template, entry)
        write_package(directory / (name + ".zip"), files)
        write_bundle(directory / bundle, payload)
        if name == "20261129.101":
            for name, changed in [("bad-core", {"assets/siboot-aarch64": b"wrong"}),
                                  ("bad-script", {"install.sh": b"exit 0"}), ("bad-sums", {"SHA256SUMS": b""})]:
                write_package(directory / (name + ".zip"), {**files, **changed})
            write_package(directory / "duplicate.zip", files, duplicate=True)
            (directory / "bare.ipa").write_bytes(files["assets/LiveContainer+SideStore+SideInstaller.ipa"])
            signed_info = plistlib.loads(payload["Info.plist"])
            signed_info["CFBundleIdentifier"] += ".TEAM123"
            signed_info["LCCombinedSelfSignReceipt"] = "new-personal-signature"
            signed_payload = {**payload, "Info.plist": plistlib.dumps(signed_info), "Executable": b"new-code-signature"}
            write_bundle(directory / "Resigned.app", signed_payload)


class RecoveryBackupTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin" and shutil.which("clang"), "macOS Foundation is required")
    def test_verified_zip_reuse_fixed_script_and_atomic_publication(self):
        production = (ROOT / "LiveContainer/LCRecoveryBackup.m").read_text(encoding="utf-8")
        harness = Path(__file__).with_name("RecoveryBackupHarness.m").read_text(encoding="utf-8")
        with tempfile.TemporaryDirectory(prefix="lc-recovery-") as directory:
            directory = Path(directory)
            source = directory / "Recovery.m"
            binary = directory / "Recovery"
            source.write_text(harness.replace("// INSERT_RECOVERY_SOURCE", production), encoding="utf-8")
            subprocess.run(["clang", "-fmodules", "-fobjc-arc", "-fblocks", "-Wno-incomplete-implementation",
                            "-Wno-deprecated-declarations", "-I", str(ROOT / "LiveContainer"),
                            "-framework", "Foundation", "-larchive", str(source), "-o", str(binary)], check=True, timeout=60)
            fixtures = directory / "fixtures"
            fixtures.mkdir()
            package_fixtures(fixtures)
            subprocess.run([str(binary), str(fixtures)], check=True, timeout=30)


if __name__ == "__main__": unittest.main()
