"""Measure actual UIKit bar-item spacing before selecting the production change."""
import argparse
from datetime import datetime, timezone
import json
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import time

from test_background_refresh import ROOT, production_method
from render_companion_picker_original import command, extract_icon, simulator_models

BUNDLE_ID = 'com.livecontainer.ToolbarAuditPreview'

DECLARATION = '''@interface LCCompanionBridge : NSObject
+ (NSArray *)availableApps;
+ (NSString *)currentAppIdentifier;
+ (NSString *)switchBlockReason;
+ (UIImage *)navigationIconForApp:(NSString *)identifier;
+ (UIImage *)currentNavigationIcon;
+ (UIButton *)navigationButton NS_SWIFT_NAME(makeNavigationButton());
+ (UIMenu *)navigationMenu;
+ (BOOL)openApp:(NSString *)identifier;
+ (BOOL)openApp:(NSString *)identifier URL:(NSURL * _Nullable)url NS_SWIFT_NAME(openApp(_:url:));
+ (BOOL)isPrimaryNavigation:(UINavigationController *)navigation;
+ (NSArray<UIBarButtonItem *> *)withoutSwitcher:(NSArray<UIBarButtonItem *> *)items;
+ (void)updateNavigationForController:(UIViewController *)controller NS_SWIFT_NAME(updateNavigation(for:));
@end
'''


def live_source():
    tabs = (ROOT / 'LiveContainerSwiftUI/Views/LCTabView.swift').read_text(encoding='utf-8')
    sources = (ROOT / 'LiveContainerSwiftUI/Views/LCAltStoreSourcesView.swift').read_text(encoding='utf-8')
    result = Path(__file__).with_name('ThreeAppToolbarPreview.swift').read_text(encoding='utf-8')
    result = result.replace('// INSERT_LIVE_CONTROLS', tabs[tabs.index('private struct LCCompanionMenuButton:'):tabs.index('struct LCTabView:')])
    result = result.replace('// INSERT_SOURCES_TOOLBAR', production_method(sources, '.toolbar {')).replace('.loc', '')
    helpers = '@ViewBuilder\n' + production_method(sources, 'private var sourcesAddControls:') + '\n' + production_method(sources, 'private var sourcesRefreshControl:')
    result = result.replace('// INSERT_SOURCES_HELPERS', helpers).replace('.loc', '')
    strings = json.loads((ROOT / 'Resources/Localizable.xcstrings').read_text(encoding='utf-8'))['strings']
    keys = ['lc.appList.installation', 'lc.appList.installFromIpa', 'lc.appList.installFromUrl', 'lc.sources.addSource', 'lc.sources.refreshAll']
    for key in keys:
        value = strings[key]['localizations']['zh-Hans']['stringUnit']['value']
        result = result.replace('"' + key + '"', json.dumps(value, ensure_ascii=False))
    return result


def download_source():
    source = (ROOT / 'LiveContainerSwiftUI/Views/AppList/LCDownloadView.swift').read_text(encoding='utf-8')
    source += '''
extension String { var loc: String { NSLocalizedString(self, comment: "") } }
extension DownloadHelper {
    static func preview() -> DownloadHelper {
        let result = DownloadHelper()
        let args = ProcessInfo.processInfo.arguments
        let now = ProcessInfo.processInfo.systemUptime
        var transfer = LCDownloadTransfer(now: now - 2)
        transfer.record(received: 12_345_678, expected: args.contains("unknown") ? -1 : 54_000_000, now: now - 1)
        if args.contains("waiting") { transfer.record(received: 12_345_678, expected: -1, now: now - 4) }
        result.apply(transfer)
        result.isDownloading = true
        return result
    }
}
'''
    return source


def build_app(output, store, installer):
    production = (ROOT / 'LiveContainer/LCSharedUtils.m').read_text(encoding='utf-8')
    signatures = ['+ (UIImage *)currentNavigationIcon', '+ (UIButton *)navigationButton', '+ (UIMenu *)navigationMenu',
                  '+ (BOOL)isPrimaryNavigation:', '+ (NSArray<UIBarButtonItem *> *)withoutSwitcher:', '+ (void)updateNavigationForController:']
    source = Path(__file__).with_name('ToolbarAuditBridge.m').read_text(encoding='utf-8')
    source = source.replace('// INSERT_DECLARATION', DECLARATION)
    source = source.replace('// INSERT_METHODS', '\n'.join(production_method(production, signature) for signature in signatures))
    file = output / 'ToolbarAuditPreview.m'
    file.write_text(source, encoding='utf-8')
    app = output / 'ToolbarAuditPreview.app'
    app.mkdir(exist_ok=True)
    sdk = command('xcrun', '--sdk', 'iphonesimulator', '--show-sdk-path')
    arch = 'arm64' if platform.machine() == 'arm64' else 'x86_64'
    target = f'{arch}-apple-ios17.4-simulator'
    obj = output / 'PreviewBridge.o'
    command('xcrun', 'clang', '-fobjc-arc', '-fblocks', '-isysroot', sdk, '-target', target, '-c', str(file), '-o', str(obj))
    header = output / 'PreviewBridge.h'
    shared = (ROOT / 'LiveContainer/LCSharedUtils.h').read_text(encoding='utf-8')
    maintenance = shared[shared.index('@interface LCCombinedSettings'):shared.index('// Main-thread bridge')]
    shared_methods = '@interface LCSharedUtils : NSObject\n+ (NSBundle *)hostAppBundle;\n@end\n'
    header.write_text('#import <UIKit/UIKit.h>\nNS_ASSUME_NONNULL_BEGIN\n' + DECLARATION + shared_methods + maintenance + '\nNS_ASSUME_NONNULL_END\n')
    settings_obj = output / 'Settings.o'
    command('xcrun', 'clang', '-fobjc-arc', '-fblocks', '-fmodules', '-isysroot', sdk, '-target', target,
            '-I', str(ROOT / 'LiveContainer'), '-c', str(ROOT / 'LiveContainer/LCCombinedSettings.m'), '-o', str(settings_obj))
    swift = output / 'main.swift'
    swift.write_text(live_source(), encoding='utf-8')
    download = output / 'DownloadView.swift'
    download.write_text(download_source(), encoding='utf-8')
    folder = Path(__file__).parent
    command('xcrun', 'swiftc', '-sdk', sdk, '-target', target, '-import-objc-header', str(header),
            str(swift), str(folder / 'SSCompanionToolbar.swift'), str(folder / 'ActivityIndicating.swift'),
            str(download), str(ROOT / 'LiveContainerSwiftUI/Utilities/LCDownloadTransfer.swift'),
            str(ROOT / 'LiveContainerSwiftUI/Views/Settings/LCCombinedMaintenanceView.swift'),
            str(ROOT / 'LiveContainerSwiftUI/Views/Settings/LCRecoveryBackupView.swift'),
            str(ROOT / 'LiveContainerSwiftUI/Utilities/LCCombinedUpdateCatalog.swift'),
            str(obj), str(settings_obj), '-o', str(app / 'Preview'), timeout=180)
    info = {'CFBundleIdentifier': BUNDLE_ID, 'CFBundleExecutable': 'Preview', 'CFBundleName': 'Toolbar audit',
            'CFBundlePackageType': 'APPL', 'CFBundleVersion': '20261129.97.1', 'CFBundleShortVersionString': '3.8.14',
            'LCCombinedSourceURL': 'https://fwxx.fun/siboot/b328eb446a58557159258d00/triple/source.json',
            'CFBundleURLTypes': [{'CFBundleURLSchemes': ['livecontainer']}],
            'LSApplicationQueriesSchemes': ['localdevvpn'],
            'MinimumOSVersion': '17.4', 'UIDeviceFamily': [1, 2], 'UILaunchScreen': {},
            'UIApplicationSceneManifest': {'UIApplicationSupportsMultipleScenes': False,
                'UISceneConfigurations': {'UIWindowSceneSessionRoleApplication': [
                    {'UISceneConfigurationName': 'Preview', 'UISceneDelegateClassName': 'PreviewDelegate'}]}}}
    (app / 'Info.plist').write_bytes(plistlib.dumps(info))
    strings = json.loads((ROOT / 'Resources/Localizable.xcstrings').read_text(encoding='utf-8'))['strings']
    localized = {key: value['localizations']['zh-Hans']['stringUnit']['value'] for key, value in strings.items()
                 if key.startswith('lc.download.') or key == 'lc.common.cancel'}
    language = app / 'zh-Hans.lproj'
    language.mkdir(exist_ok=True)
    (language / 'Localizable.strings').write_bytes(plistlib.dumps(localized))
    shutil.copy2(ROOT / 'Resources/Assets.xcassets/AppIcon.appiconset/AppIcon1024.png', app / 'ui.png')
    extract_icon(store, app / 'builtinSideStore.png')
    extract_icon(installer, app / 'builtinSideInstaller.png')
    command('codesign', '--force', '--sign', '-', str(app))
    return app


def capture(device, mode, style, state, output):
    name = f'{mode}-{style}-{state}'
    launched = command('xcrun', 'simctl', 'launch', '--terminate-running-process', device, BUNDLE_ID,
            mode, style, *state.split('-'), '-AppleLanguages', '(zh-Hans)', timeout=180)
    with (output / 'launches.txt').open('a') as log:
        log.write(f'{datetime.now(timezone.utc).isoformat()} {name} {launched}\n')
    container = Path(command('xcrun', 'simctl', 'get_app_container', device, BUNDLE_ID, 'data'))
    ready = container / 'Documents/layout.json'
    deadline = time.monotonic() + 60
    while not ready.exists() and time.monotonic() < deadline:
        time.sleep(.25)
    assert ready.exists(), name
    data = json.loads(ready.read_text())
    (output / f'{name}.json').write_text(json.dumps(data, ensure_ascii=False, indent=2))
    command('xcrun', 'simctl', 'io', device, 'screenshot', str(output / f'{name}.png'), timeout=180)
    command('xcrun', 'simctl', 'terminate', device, BUNDLE_ID)
    ready.unlink()
    if state == 'opened':
        assert {'LiveContainer', 'SideStore', 'SideInstaller'}.issubset(data['labels']), data
    assert data['switcherCount'] == (0 if mode.startswith('maintenance') else 1) and data['busyGroupPreserved']
    if state == 'action':
        assert data['originalActionCount'] == 1
    print('Rendered', name, flush=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--sidestore-ipa', type=Path, required=True)
    parser.add_argument('--sideinstaller-ipa', type=Path, required=True)
    parser.add_argument('--family', choices=['iPhone', 'iPad'], default='iPhone')
    args, _ = parser.parse_known_args()
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    app = build_app(output, args.sidestore_ipa, args.sideinstaller_ipa)
    for family in ['iPhone', 'iPad']:
        family_output = output / family
        family_output.mkdir(exist_ok=True)
        render_family(family, app, family_output)


def render_family(requested_family, app, output):
    family, runtime, selected = next(row for row in simulator_models() if row[0] == requested_family)
    device = selected['udid']
    simulator_was_open = subprocess.run(['pgrep', '-x', 'Simulator'], capture_output=True).returncode == 0
    resource = {'device': device, 'name': selected['name'], 'runtime': runtime, 'app': BUNDLE_ID,
                'started_at': datetime.now(timezone.utc).isoformat(), 'port': None,
                'stop_method': 'simctl terminate/uninstall app; shutdown task-booted simulator'}
    (output / 'resources.json').write_text(json.dumps(resource, indent=2))
    try:
        developer = Path(command('xcode-select', '-p'))
        simulator = developer / 'Applications/Simulator.app'
        subprocess.run(['open', '-a', str(simulator), '--args', '-CurrentDeviceUDID', device], check=False, timeout=30)
        if selected['state'] != 'Booted':
            command('xcrun', 'simctl', 'boot', device)
        command('xcrun', 'simctl', 'bootstatus', device, '-b', timeout=600)
        command('xcrun', 'simctl', 'install', device, str(app), timeout=600)
        cases = [('maintenance', 'light', 'closed'), ('maintenance', 'dark', 'closed'),
                 ('maintenance-update', 'light', 'closed'), ('maintenance-vpn', 'light', 'closed'),
                 ('maintenance-vpn', 'dark', 'closed'), ('maintenance-backup', 'light', 'closed'),
                 ('download', 'light', 'known'), ('download', 'dark', 'unknown')]
        if family == 'iPad':
            cases += [('ss-apps', 'light', 'action'), ('ss-sources', 'light', 'busy'),
                      ('lc-sources', 'light', 'closed'), ('si', 'light', 'details')]
        for mode, style, state in cases:
            capture(device, mode, style, state, output)
        resource['status'] = 'passed'
    finally:
        cleanup = [['xcrun', 'simctl', 'terminate', device, BUNDLE_ID],
                   ['xcrun', 'simctl', 'uninstall', device, BUNDLE_ID]]
        if selected['state'] != 'Booted':
            cleanup.append(['xcrun', 'simctl', 'shutdown', device])
        if not simulator_was_open:
            cleanup.append(['osascript', '-e', 'tell application "Simulator" to quit'])
        resource['cleanup'] = []
        for arguments in cleanup:
            try:
                result = subprocess.run(arguments, timeout=45, check=False, capture_output=True)
                resource['cleanup'].append({'command': arguments[:3], 'exit_code': result.returncode})
            except subprocess.TimeoutExpired:
                resource['cleanup'].append({'command': arguments[:3], 'timeout': True})
        resource['finished_at'] = datetime.now(timezone.utc).isoformat()
        resource['cleanup_attempted'] = True
        (output / 'resources.json').write_text(json.dumps(resource, indent=2))
        # The existing workflow uploads only the top level of its output path.
        for file in output.iterdir():
            if file.suffix in {'.png', '.json', '.txt', '.mp4'}:
                shutil.copy2(file, output.parent / f'{family}-{file.name}')


if __name__ == '__main__':
    main()
