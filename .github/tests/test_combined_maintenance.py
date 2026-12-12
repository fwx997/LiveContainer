"""Exercise one real settings file through the host, SideStore and SideInstaller."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from test_background_refresh import production_method

ROOT = Path(__file__).resolve().parents[2]

HOST = r'''
#import "LCSharedUtils.h"
static NSURL *fixture;
void configureTestHost(NSString *path) { fixture = [NSURL fileURLWithPath:path]; }
@implementation LCSharedUtils
+ (NSURL *)appGroupPath { return fixture; }
+ (NSBundle *)hostAppBundle { return [NSBundle bundleWithURL:[fixture URLByAppendingPathComponent:@"Host.bundle"]]; }
@end
'''

PROGRAM = r'''
import Foundation
@MainActor final class UIApplication {
    enum State { case active, background }
    static let shared = UIApplication()
    var applicationState = State.active
    var opens = 0
    var onOpen: (() -> Void)?
    func open(_ url: URL) async -> Bool { opens += 1; onOpen?(); return true }
}
@MainActor final class Engine {
    static let callbackScheme: String? = "sideinstaller-TEST"
    var autoStartVPN = true
    var localDevVPNInstalled = true
    var vpnConnected = false
    struct ProbeFailure { let logText: String }
    var probeFailure: ProbeFailure?
    func wireGuardProblem() async -> ProbeFailure? { probeFailure }
    var lastVPNStartAttempt: Date?
    func startLocalDevVPN() async -> Bool { fatalError("The host's target must be used") }
    func log(_ text: String) {}
    func settleNetworkStatus() async {}
    func refreshNetworkStatus() {}
    // INSERT_ENGINE
}
configureTestHost(CommandLine.arguments[1])
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
let host = folder.appendingPathComponent("Host.bundle")
try FileManager.default.createDirectory(at: host, withIntermediateDirectories: true)
let info: [String: Any] = ["CFBundleIdentifier": "test.live", "LCCombinedSourceURL": "https://default.example/triple/source.json"]
try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: host.appendingPathComponent("Info.plist"))
UserDefaults.standard.set(false, forKey: VPNAppPreferences.autoOpenKey)
UserDefaults.standard.set("shortcut", forKey: VPNAppPreferences.destinationKey)
defer {
    UserDefaults.standard.removeObject(forKey: VPNAppPreferences.autoOpenKey)
    UserDefaults.standard.removeObject(forKey: VPNAppPreferences.destinationKey)
}
precondition(VPNAppPreferences.automaticallyOpens(), "Old per-app settings must not override the unified default")
precondition(CompanionMaintenanceSettings.configuration?["autoOpen"] as? Bool == true)
precondition(LCCombinedSettings.configuration()["updateSource"] as? String == "https://default.example/triple/source.json")
precondition(LCCombinedSettings.normalizedUpdateURL("https://example.com")?.absoluteString == "https://example.com/source.json")
try LCCombinedSettings.update(["autoOpen": false, "updateSource": "https://custom.example/updates/?token=a%26b"])
precondition(!VPNAppPreferences.automaticallyOpens())
precondition(CompanionMaintenanceSettings.configuration?["autoOpen"] as? Bool == false)
precondition(LCCombinedSettings.configuration()["updateSource"] as? String == "https://custom.example/updates/source.json?token=a%26b")
for callback in ["livecontainer2", "sidestore-TEST", "sideinstaller-TEST"] {
    let expected = "localdevvpn://enable?scheme=\(callback)"
    precondition(LCCombinedSettings.vpnLaunchURL(callbackScheme: callback)?.absoluteString == expected)
    precondition(VPNAppPreferences.launchURL(callbackScheme: callback)?.absoluteString == expected)
    precondition(CompanionMaintenanceSettings.launchURL(callbackScheme: callback)?.absoluteString == expected)
}
try LCCombinedSettings.update(["destination": "shortcut", "shortcutName": "VPN & 返回"])
let shortcut = try XCTUnwrap(CompanionMaintenanceSettings.launchURL(callbackScheme: "test"))
precondition(URLComponents(url: shortcut, resolvingAgainstBaseURL: false)?.queryItems?.first?.value == "VPN & 返回")
precondition(VPNAppPreferences.destination() == .shortcut)
try LCCombinedSettings.update(["destination": "customURL", "customURL": "wireguard://"])
precondition(VPNAppPreferences.launchURL()?.absoluteString == "wireguard://")
try LCCombinedSettings.update(["customURL": "https://example.com"])
precondition(CompanionMaintenanceSettings.launchURL(callbackScheme: "test") == nil)
let saved = LCCombinedSettings.configuration()["updateSource"] as? String
for bad in ["http://example.com", "https://u:p@example.com", "https://example.com/#x", "file:///tmp/test", ""] {
    do { try LCCombinedSettings.update(["updateSource": bad]); fatalError("Accepted invalid update address") }
    catch { precondition(LCCombinedSettings.configuration()["updateSource"] as? String == saved) }
}
let response = HTTPURLResponse(url: URL(string: "https://default.example/source.json")!, statusCode: 200, httpVersion: nil, headerFields: nil)!
let data = Data(#"{"apps":[{"bundleIdentifier":"com.kdt.livecontainer","versions":[{"buildVersion":"20261129.97.1"},{"buildVersion":"20261129.103"},{"buildVersion":"invalid"}]}]}"#.utf8)
let latest = try LCCombinedUpdateCatalog.latestBuild(data: data, response: response)
precondition(latest == "20261129.103")
let unrelated = Data(#"{"apps":[{"bundleIdentifier":"other","versions":[{"buildVersion":"99999999"}]}]}"#.utf8)
do { _ = try LCCombinedUpdateCatalog.latestBuild(data: unrelated, response: response); fatalError("Accepted unrelated app") } catch {}
let settings = folder.appendingPathComponent("LiveContainer/combined-maintenance.plist")
precondition(FileManager.default.fileExists(atPath: settings.path))
try LCCombinedSettings.update(["autoOpen": true, "destination": "customURL", "customURL": "wireguard://"])
let engine = Engine()
UIApplication.shared.onOpen = { engine.vpnConnected = true }
let shortcutResult = await CompanionMaintenanceSettings.$isShortcut.withValue(true) { await engine.tunnelUp() }
precondition(!shortcutResult && UIApplication.shared.opens == 0)
UIApplication.shared.applicationState = .background
let backgroundResult = await engine.tunnelUp()
precondition(!backgroundResult && UIApplication.shared.opens == 0)
UIApplication.shared.applicationState = .active
try LCCombinedSettings.update(["autoOpen": false])
let disabledResult = await engine.tunnelUp()
precondition(!disabledResult && UIApplication.shared.opens == 0)
try LCCombinedSettings.update(["autoOpen": true])
let foregroundResult = await engine.tunnelUp()
precondition(foregroundResult && UIApplication.shared.opens == 1)
let connectedResult = await engine.tunnelUp()
precondition(connectedResult && UIApplication.shared.opens == 1)
engine.probeFailure = .init(logText: "Loopback not responding")
let unavailable = await engine.tunnelUp()
precondition(!unavailable && UIApplication.shared.opens == 1)
engine.probeFailure = nil
let restored = await engine.tunnelUp()
precondition(restored && UIApplication.shared.opens == 1)
print("Shared defaults, both embedded clients, all VPN targets, update source and catalog checks passed")
func XCTUnwrap<T>(_ value: T?) throws -> T {
    guard let value else { throw NSError(domain: "fixture", code: 1) }
    return value
}
'''


@unittest.skipUnless(sys.platform == "darwin" and shutil.which("swiftc"), "macOS Foundation and Swift are required")
class CombinedMaintenanceTests(unittest.TestCase):
    def test_host_and_both_companions_share_one_configuration(self):
        store = Path(os.environ["SIDESTORE_SOURCE"])
        installer = Path(os.environ["SIDEINSTALLER_SOURCE"])
        with tempfile.TemporaryDirectory(prefix="lc-maintenance-") as temporary:
            folder = Path(temporary)
            stub = folder / "Host.m"
            stub.write_text(HOST, encoding="utf-8")
            header = folder / "Bridge.h"
            header.write_text('#import "LCSharedUtils.h"\nvoid configureTestHost(NSString *path);\n', encoding="utf-8")
            objects = []
            for source in [stub, ROOT / "LiveContainer/LCCombinedSettings.m"]:
                obj = folder / (source.stem + ".o")
                subprocess.run(["clang", "-fmodules", "-fobjc-arc", "-fblocks", "-Wno-incomplete-implementation",
                                "-I", str(ROOT / "LiveContainer"), "-c", str(source), "-o", str(obj)], check=True, timeout=60)
                objects.append(obj)
            main = folder / "main.swift"
            engine = (installer / "ios-app/Engine.swift").read_text(encoding="utf-8")
            methods = "\n".join(production_method(engine, signature) for signature in (
                "var startsVPNWhenNeeded:", "private func startConfiguredVPN()", "func tunnelUp()"))
            main.write_text(PROGRAM.replace("// INSERT_ENGINE", methods), encoding="utf-8")
            binary = folder / "checks"
            sources = [store / "SideStore/Core/DeviceApi/VPNAppPreferences.swift",
                       installer / "ios-app/CompanionMaintenanceSettings.swift",
                       ROOT / "LiveContainerSwiftUI/Utilities/LCCombinedUpdateCatalog.swift", main]
            subprocess.run(["swiftc", "-swift-version", "6", "-I", str(ROOT / "LiveContainer"),
                            "-import-objc-header", str(header), *map(str, sources), *map(str, objects),
                            "-o", str(binary)], check=True, timeout=120)
            subprocess.run([str(binary), str(folder)], check=True, timeout=30)


if __name__ == "__main__":
    unittest.main()
