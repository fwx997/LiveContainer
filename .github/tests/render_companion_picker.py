"""Render the exact old/new SwiftUI toolbar composition on the iOS simulator."""
import argparse
import json
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import time

from test_background_refresh import ROOT, production_method
from render_companion_picker_original import command, extract_icon, production_source, simulator_models

BUNDLE_ID = 'com.livecontainer.ToolbarWidthPreview'


def swift_source():
    apps = (ROOT / 'LiveContainerSwiftUI/Views/AppList/LCAppListView.swift').read_text(encoding='utf-8')
    tabs = (ROOT / 'LiveContainerSwiftUI/Views/LCTabView.swift').read_text(encoding='utf-8')
    result = Path(__file__).with_name('ToolbarWidthPreview.swift').read_text(encoding='utf-8')
    replacements = {
        '// INSERT_CONTROLS': tabs[tabs.index('private struct LCCompanionMenuButton:'):tabs.index('struct LCTabView:')],
        '// INSERT_INSTALL_MENU': production_method(apps, 'private var installMenu:'),
        '// INSERT_LEADING_CONTROLS': '@ViewBuilder\n' + production_method(apps, 'private var appListInstallControl:') + '\n' + production_method(apps, 'private var appListLeadingControls:'),
        '// INSERT_ORIGINAL_TOOLBAR': Path(__file__).with_name('OriginalToolbar.txt').read_text(encoding='utf-8'),
    }
    for marker, code in replacements.items():
        result = result.replace(marker, code)
    result = result.replace('.loc', '')
    strings = json.loads((ROOT / 'Resources/Localizable.xcstrings').read_text(encoding='utf-8'))['strings']
    for key in ('lc.appList.installation', 'lc.appList.installFromIpa', 'lc.appList.installFromUrl'):
        value = strings[key]['localizations']['zh-Hans']['stringUnit']['value']
        result = result.replace('"' + key + '"', json.dumps(value, ensure_ascii=False))
    return result


def build_app(output, store, installer):
    app = output / 'ToolbarWidthPreview.app'
    app.mkdir(parents=True, exist_ok=True)
    sdk = command('xcrun', '--sdk', 'iphonesimulator', '--show-sdk-path')
    arch = 'arm64' if platform.machine() == 'arm64' else 'x86_64'
    target = f'{arch}-apple-ios17.4-simulator'
    header = output / 'PreviewBridge.h'
    source = production_source().split('@interface PreviewDelegate')[0]
    declaration = source[source.index('@interface LCCompanionBridge'):source.index('@end') + 4]
    declaration = declaration.replace('+ (UIButton *)navigationButton;', '+ (UIButton *)navigationButton NS_SWIFT_NAME(makeNavigationButton());')
    header.write_text('#import <UIKit/UIKit.h>\nNS_ASSUME_NONNULL_BEGIN\n' + declaration + '\nNS_ASSUME_NONNULL_END\n')
    bridge = output / 'PreviewBridge.m'
    bridge.write_text(source)
    obj = output / 'PreviewBridge.o'
    command('xcrun', 'clang', '-fobjc-arc', '-fblocks', '-isysroot', sdk, '-target', target, '-c', str(bridge), '-o', str(obj))
    swift = output / 'main.swift'
    swift.write_text(swift_source())
    command('xcrun', 'swiftc', '-sdk', sdk, '-target', target, '-import-objc-header', str(header), str(swift), str(obj), '-o', str(app / 'Preview'))
    info = {'CFBundleIdentifier': BUNDLE_ID, 'CFBundleExecutable': 'Preview', 'CFBundleName': 'Toolbar preview',
            'CFBundlePackageType': 'APPL', 'CFBundleVersion': '1', 'CFBundleShortVersionString': '1.0',
            'MinimumOSVersion': '17.4', 'UIDeviceFamily': [1, 2], 'UILaunchScreen': {},
            'UIApplicationSceneManifest': {'UIApplicationSupportsMultipleScenes': False,
                'UISceneConfigurations': {'UIWindowSceneSessionRoleApplication': [
                    {'UISceneConfigurationName': 'Preview', 'UISceneDelegateClassName': 'PreviewDelegate'}]}}}
    (app / 'Info.plist').write_bytes(plistlib.dumps(info))
    shutil.copy2(ROOT / 'Resources/Assets.xcassets/AppIcon.appiconset/AppIcon1024.png', app / 'ui.png')
    extract_icon(store, app / 'builtinSideStore.png')
    extract_icon(installer, app / 'builtinSideInstaller.png')
    command('codesign', '--force', '--sign', '-', str(app))
    return app


def capture(device, mode, style, opened, output):
    label = f'{mode}-{style}-{"opened" if opened else "closed"}'
    command('xcrun', 'simctl', 'launch', '--terminate-running-process', device, BUNDLE_ID, mode, style, 'grouped', 'opened' if opened else 'closed')
    container = Path(command('xcrun', 'simctl', 'get_app_container', device, BUNDLE_ID, 'data'))
    ready = container / 'Documents/layout.json'
    deadline = time.monotonic() + 90
    while not ready.exists() and time.monotonic() < deadline:
        time.sleep(.25)
    command('xcrun', 'simctl', 'io', device, 'screenshot', str(output / (label + '.png')), timeout=180)
    if not ready.exists():
        raise RuntimeError('No recorded toolbar layout: ' + label)
    data = json.loads(ready.read_text())
    (output / (label + '.json')).write_text(json.dumps(data, ensure_ascii=False, indent=2))
    command('xcrun', 'simctl', 'terminate', device, BUNDLE_ID)
    ready.unlink()
    assert data.get('systemMenu'), data
    if opened:
        assert {'LiveContainer', 'SideStore', 'SideInstaller'}.issubset(data['labels']), data
    if mode == 'install':
        assert len([label for label in data['labels'] if label != '我的应用']) >= 2, data
    print('Rendered', label, data['buttonFrame'], flush=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--sidestore-ipa', type=Path, required=True)
    parser.add_argument('--sideinstaller-ipa', type=Path, required=True)
    args, _ = parser.parse_known_args()
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    app = build_app(output, args.sidestore_ipa, args.sideinstaller_ipa)
    subprocess.run(['open', '-a', 'Simulator'], check=False, timeout=30)
    family, runtime, selected = next(row for row in simulator_models() if row[0] == 'iPhone')
    device = selected['udid']
    if selected['state'] != 'Booted':
        command('xcrun', 'simctl', 'boot', device)
    command('xcrun', 'simctl', 'bootstatus', device, '-b', timeout=600)
    command('xcrun', 'simctl', 'install', device, str(app), timeout=600)
    for mode, style, opened in [('before', 'light', False), ('after', 'light', False), ('after', 'dark', False), ('after', 'light', True), ('after', 'dark', True), ('install', 'light', False), ('busy', 'light', False)]:
        capture(device, mode, style, opened, output)
    (output / 'environment.json').write_text(json.dumps({'device': selected['name'], 'runtime': runtime, 'layout': 'Extracted production SwiftUI and UIButton.menu', 'packaged': False}, indent=2))
    command('xcrun', 'simctl', 'shutdown', device)


if __name__ == '__main__':
    main()
