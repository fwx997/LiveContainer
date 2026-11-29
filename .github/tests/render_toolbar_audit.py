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


def build_app(output, store, installer):
    production = (ROOT / 'LiveContainer/LCSharedUtils.m').read_text(encoding='utf-8')
    signatures = ['+ (UIImage *)currentNavigationIcon', '+ (UIButton *)navigationButton', '+ (UIMenu *)navigationMenu']
    source = Path(__file__).with_name('ToolbarAuditPreview.m').read_text(encoding='utf-8')
    source = source.replace('// INSERT_MENU', '\n'.join(production_method(production, signature) for signature in signatures))
    file = output / 'ToolbarAuditPreview.m'
    file.write_text(source, encoding='utf-8')
    app = output / 'ToolbarAuditPreview.app'
    app.mkdir(exist_ok=True)
    sdk = command('xcrun', '--sdk', 'iphonesimulator', '--show-sdk-path')
    arch = 'arm64' if platform.machine() == 'arm64' else 'x86_64'
    command('xcrun', 'clang', '-fobjc-arc', '-fblocks', '-isysroot', sdk, '-target', f'{arch}-apple-ios17.4-simulator',
            '-framework', 'UIKit', '-framework', 'Foundation', str(file), '-o', str(app / 'Preview'))
    info = {'CFBundleIdentifier': BUNDLE_ID, 'CFBundleExecutable': 'Preview', 'CFBundleName': 'Toolbar audit',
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
    name = f'{mode}-{style}-' + ('opened' if opened else 'closed')
    command('xcrun', 'simctl', 'launch', '--terminate-running-process', device, BUNDLE_ID,
            mode, style, 'opened' if opened else 'closed', timeout=180)
    container = Path(command('xcrun', 'simctl', 'get_app_container', device, BUNDLE_ID, 'data'))
    ready = container / 'Documents/layout.json'
    deadline = time.monotonic() + 60
    while not ready.exists() and time.monotonic() < deadline:
        time.sleep(.25)
    assert ready.exists(), name
    data = json.loads(ready.read_text())
    (output / f'{name}.json').write_text(json.dumps(data, ensure_ascii=False, indent=2))
    command('xcrun', 'simctl', 'io', device, 'screenshot', str(output / f'{name}.png'), timeout=60)
    command('xcrun', 'simctl', 'terminate', device, BUNDLE_ID)
    ready.unlink()
    if opened:
        assert {'LiveContainer', 'SideStore', 'SideInstaller'}.issubset(data['labels']), data
    print('Rendered', name, flush=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--output', type=Path, required=True)
    parser.add_argument('--sidestore-ipa', type=Path, required=True)
    parser.add_argument('--sideinstaller-ipa', type=Path, required=True)
    args, _ = parser.parse_known_args()
    output = args.output.resolve()
    output.mkdir(parents=True, exist_ok=True)
    app = build_app(output, args.sidestore_ipa, args.sideinstaller_ipa)
    family, runtime, selected = next(row for row in simulator_models() if row[0] == 'iPhone')
    device = selected['udid']
    resource = {'device': device, 'name': selected['name'], 'runtime': runtime, 'app': BUNDLE_ID,
                'started_at': datetime.now(timezone.utc).isoformat(), 'port': None,
                'stop_method': 'simctl terminate/uninstall app; shutdown task-booted simulator'}
    (output / 'resources.json').write_text(json.dumps(resource, indent=2))
    try:
        if selected['state'] != 'Booted':
            command('xcrun', 'simctl', 'boot', device)
        command('xcrun', 'simctl', 'bootstatus', device, '-b', timeout=600)
        command('xcrun', 'simctl', 'install', device, str(app), timeout=600)
        for mode in ['before', 'native', 'native-group', 'negative']:
            capture(device, mode, 'light', False, output)
        capture(device, 'native', 'light', True, output)
        capture(device, 'native', 'dark', False, output)
        resource['status'] = 'passed'
    finally:
        subprocess.run(['xcrun', 'simctl', 'terminate', device, BUNDLE_ID], timeout=30, check=False)
        subprocess.run(['xcrun', 'simctl', 'uninstall', device, BUNDLE_ID], timeout=30, check=False)
        if selected['state'] != 'Booted':
            subprocess.run(['xcrun', 'simctl', 'shutdown', device], timeout=30, check=False)
        resource['finished_at'] = datetime.now(timezone.utc).isoformat()
        resource['cleanup_attempted'] = True
        (output / 'resources.json').write_text(json.dumps(resource, indent=2))


if __name__ == '__main__':
    main()
