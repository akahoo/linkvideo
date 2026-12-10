#!/usr/bin/env python3
"""Build and verify an unsigned iOS IPA and a source-only ZIP using local Xcode.

--bundle-icons uses PNG icons declared in CFBundleIcons instead of actool. This
keeps device builds usable on hosts without a working CoreSimulator service.
It changes only generated build products, never the Xcode project or app source.
"""
from pathlib import Path
import argparse
import hashlib
import json
import os
import plistlib
import struct
import subprocess
import zipfile

ROOT = Path(__file__).resolve().parents[1]
ICON = ROOT / 'DouCun/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png'
LOGS = ROOT / '.validation'
VERSION = '1.7.1'
BUILD = 14
APP_NAME = 'DouCun'


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run(command, **kwargs):
    return subprocess.check_output(command, text=True, **kwargs).strip()


def source_fingerprint():
    paths = list((ROOT / 'DouCun').rglob('*')) + [ROOT / 'DouCun.xcodeproj/project.pbxproj']
    return {str(p.relative_to(ROOT)): digest(p) for p in sorted(paths) if p.is_file()}


def png_dimensions(data):
    if data[:8] != b'\x89PNG\r\n\x1a\n' or data[12:16] != b'IHDR':
        raise RuntimeError('Invalid PNG icon')
    return struct.unpack('>II', data[16:24])


def install_bundle_icons(app):
    assert png_dimensions(ICON.read_bytes()) == (1024, 1024)
    sizes = {
        'AppIcon20x20@2x.png': 40, 'AppIcon20x20@3x.png': 60,
        'AppIcon29x29@2x.png': 58, 'AppIcon29x29@3x.png': 87,
        'AppIcon40x40@2x.png': 80, 'AppIcon40x40@3x.png': 120,
        'AppIcon60x60@2x.png': 120, 'AppIcon60x60@3x.png': 180,
        'AppIcon20x20~ipad.png': 20, 'AppIcon20x20@2x~ipad.png': 40,
        'AppIcon29x29~ipad.png': 29, 'AppIcon29x29@2x~ipad.png': 58,
        'AppIcon40x40~ipad.png': 40, 'AppIcon40x40@2x~ipad.png': 80,
        'AppIcon76x76~ipad.png': 76, 'AppIcon76x76@2x~ipad.png': 152,
        'AppIcon83.5x83.5@2x~ipad.png': 167,
    }
    for filename, size in sizes.items():
        source = ICON.parent / f'AppIcon-{size}.png'
        assert png_dimensions(source.read_bytes()) == (size, size)
        (app / filename).write_bytes(source.read_bytes())
        assert png_dimensions((app / filename).read_bytes()) == (size, size)
    info_path = app / 'Info.plist'
    info = plistlib.loads(info_path.read_bytes())
    for key, names in [('CFBundleIcons', ['AppIcon20x20', 'AppIcon29x29', 'AppIcon40x40', 'AppIcon60x60']),
                       ('CFBundleIcons~ipad', ['AppIcon20x20', 'AppIcon29x29', 'AppIcon40x40', 'AppIcon76x76', 'AppIcon83.5x83.5'])]:
        info[key] = {'CFBundlePrimaryIcon': {'CFBundleIconFiles': names, 'UIPrerenderedIcon': False}}
    info_path.write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))


def verify_app(app):
    info = plistlib.loads((app / 'Info.plist').read_bytes())
    assert info['CFBundleIdentifier'] == 'com.personal.LinkVideo'
    assert (info['CFBundleShortVersionString'], info['CFBundleVersion']) == (VERSION, str(BUILD))
    assert info['CFBundleDisplayName'] == APP_NAME
    assert info['CFBundleName'] == APP_NAME and info['CFBundleExecutable'] == APP_NAME
    assert info['MinimumOSVersion'] == '16.0'
    assert info.get('NSPhotoLibraryAddUsageDescription')
    assert 'NSPhotoLibraryUsageDescription' not in info
    assert 'NSAppTransportSecurity' not in info
    assert not (app / 'embedded.mobileprovision').exists()
    assert not (app / '_CodeSignature').exists()
    binary = app / info['CFBundleExecutable']
    assert run(['xcrun', 'lipo', '-archs', str(binary)]) == 'arm64'
    macho = run(['xcrun', 'vtool', '-show-build', str(binary)])
    assert 'platform IOS\n' in macho and 'minos 16.0' in macho and 'sdk 18.2' in macho
    strings = run(['/usr/bin/strings', '-a', str(binary)])
    for marker in ['--test-report', '--test-live-scenario', '--test-livephoto-pair', '--test-auto-input', '__doucun_qa__', '--test-transfer-delay', '--test-background-expire-after', '--test-background-cancel-after', '--test-force-resave', '--test-await-background', '--test-image-audio-scenario', '--test-audio-failure', '--test-confirm-static-image']:
        assert marker not in strings, f'Debug test entry remains: {marker}'
    assert (APP_NAME + ' ' + VERSION).encode('utf-8') in binary.read_bytes()
    for name in ['VideoProbe.js', 'MediaCapture.js']:
        assert digest(app / name) == digest(ROOT / 'DouCun/Resources' / name)
    for key in ['CFBundleIcons', 'CFBundleIcons~ipad']:
        names = info[key]['CFBundlePrimaryIcon']['CFBundleIconFiles']
        assert names and all(any(app.glob(name + '*.png')) for name in names)
    return {'version': VERSION, 'build': BUILD, 'displayName': APP_NAME, 'architecture': 'arm64', 'sdk': 'iOS18.2',
            'minimumOS': info['MinimumOSVersion'], 'binarySHA256': digest(binary),
            'formalPhotosPermission': 'add-only', 'testHooksExcludedFromRelease': True,
            'personallySigned': False}


def source_files():
    roots = ['DouCun', 'DouCun.xcodeproj', 'Tests', 'scripts']
    for folder in roots:
        for path in sorted((ROOT / folder).rglob('*')):
            if path.is_file() and not any(part in ['xcuserdata', '__pycache__'] for part in path.parts) and path.suffix not in ['.pyc', '.xcuserstate']:
                yield path
    for name in ['.gitignore', 'Package.swift', 'README.md', 'INSTALL-IPHONE.md',
                 'VALIDATION.md', 'LIVE-PHOTO-STATUS.md', 'BUILD-INFO.json', 'BUILDING.md']:
        path = ROOT / name
        if path.is_file():
            yield path


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bundle-icons', action='store_true')
    parser.add_argument('--skip-build', action='store_true', help='Package a previously verified build if its source fingerprint is unchanged.')
    parser.add_argument('--output-dir', type=Path, default=ROOT / 'dist')
    args = parser.parse_args()
    os.environ.setdefault('DEVELOPER_DIR', '/Applications/Xcode.app/Contents/Developer')
    LOGS.mkdir(exist_ok=True)
    mode = 'bundle-icons' if args.bundle_icons else 'catalog'
    derived = ROOT / ('.build-release-doucun-' + mode)
    app = derived / 'Build/Products/Release-iphoneos/DouCun.app'
    receipt = LOGS / ('release-receipt-' + mode + '.json')
    fingerprint = source_fingerprint()
    if args.skip_build:
        previous = json.loads(receipt.read_text())
        assert previous['sourceFiles'] == fingerprint, 'Source changed; build again.'
        verified = verify_app(app)
        assert previous['artifact'] == verified, 'Build product changed; build again.'
    else:
        command = ['xcodebuild', '-project', 'DouCun.xcodeproj', '-scheme', 'DouCun',
                   '-configuration', 'Release', '-sdk', 'iphoneos', '-destination', 'generic/platform=iOS',
                   '-derivedDataPath', str(derived), 'CODE_SIGNING_ALLOWED=NO', 'CODE_SIGNING_REQUIRED=NO']
        if args.bundle_icons:
            command += ['EXCLUDED_SOURCE_FILE_NAMES=Assets.xcassets', 'ASSETCATALOG_COMPILER_APPICON_NAME=',
                        'ASSETCATALOG_COMPILER_GENERATE_ASSET_SYMBOLS=NO']
        command += ['build']
        log = LOGS / ('release-' + mode + '.log')
        print('Building Release arm64; log:', log, flush=True)
        with log.open('w') as output:
            result = subprocess.run(command, cwd=ROOT, stdout=output, stderr=subprocess.STDOUT)
        if result.returncode:
            lines = [line for line in log.read_text().splitlines() if 'error:' in line or '** BUILD' in line]
            raise SystemExit('\n'.join(lines[-12:]) + '\nBuild failed; no IPA packaged. See ' + str(log))
        if args.bundle_icons:
            install_bundle_icons(app)
        verified = verify_app(app)
        receipt.write_text(json.dumps({'sourceFiles': fingerprint, 'artifact': verified, 'iconMode': mode}, indent=2) + '\n')
    output = args.output_dir.resolve()
    output.mkdir(parents=True, exist_ok=True)
    ipa = output / f'{APP_NAME}-v{BUILD}-unsigned.ipa'
    with zipfile.ZipFile(ipa, 'w', zipfile.ZIP_DEFLATED) as archive:
        for path in sorted(app.rglob('*')):
            if path.is_file():
                archive.write(path, 'Payload/DouCun.app/' + str(path.relative_to(app)))
    with zipfile.ZipFile(ipa) as archive:
        assert archive.testzip() is None
        names = archive.namelist()
        assert len(names) == len(set(names))
        assert all(name.startswith('Payload/DouCun.app/') for name in names)
        assert archive.read('Payload/DouCun.app/DouCun') == (app / 'DouCun').read_bytes()
        assert zipfile.Path(archive, 'Payload/DouCun.app/DouCun').exists()
        binary_entry = archive.getinfo('Payload/DouCun.app/DouCun')
        assert (binary_entry.external_attr >> 16) & 0o111
    info_path = ROOT / 'BUILD-INFO.json'
    build_info = json.loads(info_path.read_text())
    build_info.update(verified)
    build_info.update({'newIPAProduced': True, 'ipaSHA256': digest(ipa), 'iconPackaging': mode,
                       'iconSourceSHA256': digest(ICON), 'sourceFingerprint': fingerprint})
    info_path.write_text(json.dumps(build_info, ensure_ascii=False, indent=2) + '\n')
    source_zip = output / f'{APP_NAME}-iOS-source-v{BUILD}.zip'
    with zipfile.ZipFile(source_zip, 'w', zipfile.ZIP_DEFLATED) as archive:
        for path in source_files():
            archive.write(path, 'DouCun/' + str(path.relative_to(ROOT)))
    with zipfile.ZipFile(source_zip) as archive:
        assert archive.testzip() is None
        assert len(archive.namelist()) == len(set(archive.namelist()))
        assert not any('/.validation/' in name or '/Migration/' in name or '/Research/' in name for name in archive.namelist())
        for path in source_files():
            assert archive.read('DouCun/' + str(path.relative_to(ROOT))) == path.read_bytes()
    checksums = {ipa.name: digest(ipa), source_zip.name: digest(source_zip)}
    (output / 'SHA256SUMS.txt').write_text(''.join(value + '  ' + name + '\n' for name, value in checksums.items()))
    (output / 'BUILD-INFO.json').write_bytes(info_path.read_bytes())
    print(json.dumps({'files': {name: str(output / name) for name in checksums}, 'sha256': checksums,
                      'verification': verified, 'iconPackaging': mode}, ensure_ascii=False, indent=2))


if __name__ == '__main__':
    main()
