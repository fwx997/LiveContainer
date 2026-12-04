"""Render the production helper controls in their native navigation containers."""
import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import platform
import plistlib
import subprocess
import time

from test_background_refresh import ROOT, production_method
from render_companion_picker import command, simulator_models

BUNDLE = "com.livecontainer.NetworkAssistantPreview"


def source(store):
    live = (ROOT / "LiveContainerSwiftUI/Views/Settings/LCCombinedMaintenanceView.swift").read_text(encoding="utf-8")
    view = production_method(live, "struct LCNetworkAssistantView:")
    model = "@MainActor\n" + production_method(live, "private final class LCCombinedSettingsModel:")
    ss = (store / "SideStore/Views/Settings/Advanced/UserCustomizations/UserCustomizationsView.swift").read_text(encoding="utf-8")
    parts = [production_method(ss, signature) for signature in
             ("private var sharedNetworkAssistantSection:", "private func checkNetworkAssistant(",
              "private func toggleRow(", "private var divider:")]
    harness = Path(__file__).with_name("NetworkAssistantPreview.swift").read_text(encoding="utf-8")
    appearance = (store / "SideStore/Core/Theme/SettingsAppearance.swift").read_text(encoding="utf-8")
    return harness.replace("// LIVE_PRODUCTION", view + "\n" + model).replace("// STORE_PRODUCTION", "\n".join(parts)) + "\n" + appearance


def build(output, store):
    app = output / "NetworkAssistantPreview.app"
    app.mkdir(parents=True, exist_ok=True)
    swift = output / "NetworkAssistantPreview.swift"
    swift.write_text(source(store), encoding="utf-8")
    sdk = command("xcrun", "--sdk", "iphonesimulator", "--show-sdk-path")
    arch = "arm64" if platform.machine() == "arm64" else "x86_64"
    command("xcrun", "swiftc", "-sdk", sdk, "-target", f"{arch}-apple-ios17.4-simulator",
            "-parse-as-library", str(swift), "-o", str(app / "Preview"), timeout=180)
    info = {"CFBundleIdentifier": BUNDLE, "CFBundleExecutable": "Preview", "CFBundleName": "Network helper preview",
            "CFBundlePackageType": "APPL", "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0",
            "MinimumOSVersion": "17.4", "UIDeviceFamily": [1, 2], "UILaunchScreen": {}}
    (app / "Info.plist").write_bytes(plistlib.dumps(info))
    locale = app / "zh-Hans.lproj"
    locale.mkdir(exist_ok=True)
    (locale / "Localizable.strings").write_text('"Cellular Refresh" = "蜂窝续签";\n'
        '"Keep the app open for cellular refresh. Use Wi-Fi for background refresh." = "蜂窝续签时保持应用前台运行。后台续签请使用 Wi-Fi。";\n', encoding="utf-8")
    command("codesign", "--force", "--sign", "-", str(app))
    return app


def capture(device, family, mode, style, output):
    command("xcrun", "simctl", "launch", "--terminate-running-process", device, BUNDLE, mode, style,
            "-AppleLanguages", "(zh-Hans)", timeout=120)
    container = Path(command("xcrun", "simctl", "get_app_container", device, BUNDLE, "data"))
    ready = container / "Documents/ready.json"
    deadline = time.monotonic() + 40
    while not ready.exists() and time.monotonic() < deadline:
        time.sleep(.25)
    if not ready.exists():
        raise RuntimeError("Native helper view did not appear")
    name = f"{family}-{mode}-{style}"
    (output / (name + ".json")).write_bytes(ready.read_bytes())
    command("xcrun", "simctl", "io", device, "screenshot", str(output / (name + ".png")), timeout=90)
    command("xcrun", "simctl", "terminate", device, BUNDLE)
    ready.unlink()
    print("Rendered", name, flush=True)


def render(app, family, runtime, selected, output):
    device = selected["udid"]
    owned_boot = selected["state"] != "Booted"
    record = {"family":family, "device":device, "runtime":runtime, "started_at":datetime.now(timezone.utc).isoformat(),
              "port":None, "stop_method":"terminate/uninstall preview; shutdown task-booted simulator"}
    try:
        print("Starting simulator", family, runtime, selected["name"], flush=True)
        if owned_boot:
            command("xcrun", "simctl", "boot", device)
        command("xcrun", "simctl", "bootstatus", device, "-b", timeout=420)
        print("Installing native preview", family, flush=True)
        command("xcrun", "simctl", "install", device, str(app), timeout=600)
        for mode in ("live", "store"):
            for style in ("light", "dark"):
                capture(device, family, mode, style, output)
        record["status"] = "passed"
    finally:
        cleanup = [["xcrun", "simctl", "terminate", device, BUNDLE],
                   ["xcrun", "simctl", "uninstall", device, BUNDLE]]
        if owned_boot:
            cleanup.append(["xcrun", "simctl", "shutdown", device])
        record["cleanup"] = [cleanup_command(arguments) for arguments in cleanup]
        (output / (family + "-resources.json")).write_text(json.dumps(record, indent=2), encoding="utf-8")


def cleanup_command(arguments):
    try:
        result = subprocess.run(arguments, capture_output=True, timeout=45)
        return {"command":arguments, "exit_code":result.returncode}
    except subprocess.TimeoutExpired:
        return {"command":arguments, "timeout":True}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--sidestore", type=Path, required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    app = build(output, args.sidestore)
    already_open = subprocess.run(["pgrep", "-x", "Simulator"], capture_output=True).returncode == 0
    subprocess.run(["open", "-a", "Simulator"], check=True, timeout=30)
    try:
        for family, runtime, selected in simulator_models():
            render(app, family, runtime, selected, output)
    finally:
        if not already_open:
            subprocess.run(["osascript", "-e", 'tell application "Simulator" to quit'], check=True, timeout=30)


if __name__ == "__main__":
    main()
