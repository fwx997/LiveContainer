"""Pin the native inputs of a recovery-only delivery to its own build."""
from hashlib import file_digest
from pathlib import Path
import plistlib
import re
from shutil import copyfileobj
from tempfile import NamedTemporaryFile
from zipfile import ZipFile


def require(ok, message):
    if not ok:
        raise ValueError(message)


def digest(path):
    with path.open('rb') as stream:
        return file_digest(stream, 'sha256').hexdigest()


def locations(root, record):
    build = record['versions']['build']
    require(re.fullmatch(r'\d{8}\.\d+(?:\.\d+)?', build), 'Invalid native input version')
    kit = root / 'ios-side' / 'siboot-triple' / build
    require(Path(record['kit']) == kit, 'Mismatched delivery kit')
    paths = {'installer': kit / 'SideInstaller-source.ipa',
             'store': root / 'artifacts' / 'native-inputs' / build / 'SideStore.ipa'}
    for path in paths.values():
        require(path.resolve() == path and path.is_relative_to(root), 'Invalid native input path')
    return paths


def describe(root, record, paths):
    return {'build': record['versions']['build'], 'run_id': record['runs']['native_applications']['id'],
            'files': {key: {'path': path.relative_to(root).as_posix(), 'sha256': digest(path),
                            'bytes': path.stat().st_size} for key, path in paths.items()}}


def verified(root, record):
    paths = locations(root, record)
    require(describe(root, record, paths) == record['native_inputs'], 'Native inputs changed or moved')
    return paths


def check_installer(source, clean):
    with ZipFile(source) as original, ZipFile(clean) as output:
        names = [n for n in original.namelist() if n.startswith('Payload/')]
        require('Payload/SideInstaller.app/Info.plist' in names, 'Missing SideInstaller app')
        require(len(names) == len(set(names)) and sorted(names) == sorted(output.namelist()),
                'SideInstaller must contain exactly the native payload')
        require(all(original.read(n) == output.read(n) for n in names), 'SideInstaller payload changed')


def copy_store(source, target):
    expected = digest(source)
    target.parent.mkdir(parents=True, exist_ok=True)
    if target.exists():
        require(digest(target) == expected, 'Conflicting SideStore input')
        return
    with NamedTemporaryFile(dir=target.parent, delete=False) as output:
        pending = Path(output.name)
    try:
        with source.open('rb') as src, pending.open('wb') as out:
            copyfileobj(src, out)
        require(digest(pending) == expected, 'Incomplete SideStore input')
        target.hardlink_to(pending)
    finally:
        pending.unlink(missing_ok=True)


def retain(root, record, files):
    """Keep the verified store IPA and use the kit's installer without its old transport."""
    paths = locations(root, record)
    check_installer(files['installer'], paths['installer'])
    with ZipFile(files['store']) as archive:
        info = plistlib.loads(archive.read('Payload/SideStore.app/Info.plist'))
        require(archive.testzip() is None and info['CFBundleShortVersionString'] == record['versions']['sidestore'],
                'Incorrect SideStore input')
    copy_store(files['store'], paths['store'])
    record['native_inputs'] = describe(root, record, paths)
    return verified(root, record)
