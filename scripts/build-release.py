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
import shutil
import struct
import subprocess
import zipfile

ROOT = Path(__file__).resolve().parents[1]
ICON = ROOT / 'DouCun/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png'
LOGS = ROOT / '.validation'
VERSION = '4.3.2'
BUILD = 104
APP_NAME = 'DouCun'


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def run(command, **kwargs):
    return subprocess.check_output(command, text=True, **kwargs).strip()


def source_fingerprint():
    paths = list((ROOT / 'DouCun').rglob('*')) + list((ROOT / 'ShareExtension').rglob('*')) + list((ROOT / 'LiveWidget').rglob('*')) + [ROOT / 'DouCun.xcodeproj/project.pbxproj']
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


def verify_app(app, *, compat=False):
    info = plistlib.loads((app / 'Info.plist').read_bytes())
    assert info['CFBundleIdentifier'] == 'com.personal.LinkVideo'
    assert (info['CFBundleShortVersionString'], info['CFBundleVersion']) == (VERSION, str(BUILD))
    assert info['CFBundleDisplayName'] == APP_NAME
    assert info['CFBundleName'] == APP_NAME and info['CFBundleExecutable'] == APP_NAME
    assert info['MinimumOSVersion'] == '16.0'
    assert info.get('NSPhotoLibraryAddUsageDescription')
    assert '分享' in info['NSPhotoLibraryUsageDescription']
    assert 'NSAppTransportSecurity' not in info
    assert info['UIBackgroundModes'] == ['processing', 'fetch']
    assert info['BGTaskSchedulerPermittedIdentifiers'] == ['com.personal.LinkVideo.process', 'com.personal.LinkVideo.refresh']
    assert not (app / 'embedded.mobileprovision').exists()
    assert not (app / '_CodeSignature').exists()
    binary = app / info['CFBundleExecutable']
    assert run(['xcrun', 'lipo', '-archs', str(binary)]) == 'arm64'
    macho = run(['xcrun', 'vtool', '-show-build', str(binary)])
    assert 'platform IOS\n' in macho and 'minos 16.0' in macho and 'sdk 18.2' in macho
    strings = run(['/usr/bin/strings', '-a', str(binary)])
    for marker in ['--test-manual-input', '--test-confirm-resave', '--test-report', '--test-live-scenario', '--test-livephoto-pair', '--test-auto-input', '__doucun_qa__', '--test-transfer-delay', '--test-background-expire-after', '--test-background-cancel-after', '--test-force-resave', '--test-await-background', '--test-image-audio-scenario', '--test-audio-failure', '--test-confirm-static-image']:
        assert marker not in strings, f'Debug test entry remains: {marker}'
    assert '单图配乐视频尚未保存'.encode('utf-8') not in binary.read_bytes()
    assert (APP_NAME + ' ' + VERSION).encode('utf-8') in binary.read_bytes()
    for name in ['VideoProbe.js', 'MediaCapture.js', 'Guide.html', 'Guide.jpg']:
        assert digest(app / name) == digest(ROOT / 'DouCun/Resources' / name)
    for key in ['CFBundleIcons', 'CFBundleIcons~ipad']:
        names = info[key]['CFBundlePrimaryIcon']['CFBundleIconFiles']
        assert names and all(any(app.glob(name + '*.png')) for name in names)
    widget = app / 'PlugIns/DouCunLive.appex'
    if compat:
        assert not widget.exists() and not info.get('NSSupportsLiveActivities')
        assert b'ActivityKit.framework' not in binary.read_bytes()
    else:
        meta = plistlib.loads((widget / 'Info.plist').read_bytes())
        assert info['NSSupportsLiveActivities'] and meta['CFBundleIdentifier'] == info['CFBundleIdentifier'] + '.Live'
        assert meta['NSExtension']['NSExtensionPointIdentifier'] == 'com.apple.widgetkit-extension'
        assert meta['CFBundleVersion'] == str(BUILD) and meta['CFBundleShortVersionString'] == VERSION
        assert run(['xcrun', 'lipo', '-archs', str(widget / 'DouCunLive')]) == 'arm64'
    extension = app / 'PlugIns/DouCunShare.appex'
    extension_info = plistlib.loads((extension / 'Info.plist').read_bytes())
    assert extension_info['CFBundleIdentifier'] == info['CFBundleIdentifier'] + '.Share'
    assert (extension_info['CFBundleShortVersionString'], extension_info['CFBundleVersion']) == (VERSION, str(BUILD))
    assert extension_info['NSExtension']['NSExtensionPointIdentifier'] == 'com.apple.share-services'
    assert extension_info['NSExtension']['NSExtensionPrincipalClass'] == 'DouCunShare.ShareViewController'
    assert extension_info['DouCunAppGroupIdentifier'] == info['DouCunAppGroupIdentifier']
    assert run(['xcrun', 'lipo', '-archs', str(extension / 'DouCunShare')]) == 'arm64'
    extension_macho = run(['xcrun', 'vtool', '-show-build', str(extension / 'DouCunShare')])
    assert 'platform IOS\n' in extension_macho and 'minos 16.0' in extension_macho and 'sdk 18.2' in extension_macho
    assert not (extension / '_CodeSignature').exists() and not (extension / 'embedded.mobileprovision').exists()
    return {'version': VERSION, 'build': BUILD, 'displayName': APP_NAME, 'architecture': 'arm64', 'sdk': 'iOS18.2',
            'minimumOS': info['MinimumOSVersion'], 'binarySHA256': digest(binary),
            'formalPhotosPermission': 'add-only for automatic photo and video saving, read-write for manual export, legacy preview and confirmed removal', 'testHooksExcludedFromRelease': True,
            'personallySigned': False, 'shareExtensionBundled': True, 'liveActivityBundled': not compat, 'shareHandoffRequiresAppGroupSignature': True,
            'backgroundProcessingScheduledBySystem': True}


def source_files():
    roots = ['DouCun', 'DouCun.xcodeproj', 'ShareExtension', 'LiveWidget', 'Tests', 'scripts']
    for folder in roots:
        for path in sorted((ROOT / folder).rglob('*')):
            if path.is_file() and not any(part in ['xcuserdata', '__pycache__'] for part in path.parts) and path.suffix not in ['.pyc', '.xcuserstate']:
                yield path
    for name in ['.gitignore', 'Package.swift', 'README.md', 'INSTALL-IPHONE.md',
                 'VALIDATION.md', 'LIVE-PHOTO-STATUS.md', 'BUILD-INFO.json', 'BUILDING.md']:
        path = ROOT / name
        if path.is_file():
            yield path


def build_share_extension(app, developer, live=False):
    module = 'DouCunLive' if live else 'DouCunShare'
    extension = app / 'PlugIns' / (module + '.appex')
    extension.mkdir(parents=True, exist_ok=True)
    compiler = developer / 'Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc'
    sdk = (developer / 'Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk').resolve()
    command = [str(compiler), '-sdk', str(sdk), '-target', 'arm64-apple-ios16.0', '-swift-version', '5',
               '-O', '-whole-module-optimization', '-parse-as-library', '-application-extension',
               '-module-name', 'DouCunShare', '-emit-executable', '-module-cache-path', str(app.parent / 'ModuleCache'),
               '-Xlinker', '-e', '-Xlinker', '_NSExtensionMain',
               '-Xlinker', '-platform_version', '-Xlinker', 'ios', '-Xlinker', '16.0', '-Xlinker', '18.2',
               '-Xlinker', '-no_adhoc_codesign', '-Xlinker', '-rpath', '-Xlinker', '@executable_path/../../Frameworks',
               str(ROOT / 'DouCun/Core/ShareLink.swift'), str(ROOT / 'DouCun/Core/ShareInbox.swift'),
               str(ROOT / 'ShareExtension/ShareViewController.swift'), '-o', str(extension / 'DouCunShare')]
    if live:
        command = command[:command.index(str(ROOT / 'DouCun/Core/ShareLink.swift'))]
        command = [module if arg == 'DouCunShare' else arg.replace('16.0', '16.1') for arg in command]
        start = command.index('-e') - 1
        del command[start:start+4]
        command += [str(ROOT / 'DouCun/App/DownloadActivity.swift'), str(ROOT / 'LiveWidget/DouCunLive.swift'), '-o', str(extension / module)]
    log = LOGS / ('release-' + module + '.log')
    with log.open('w') as output:
        result = subprocess.run(command, cwd=ROOT, stdout=output, stderr=subprocess.STDOUT)
    if result.returncode:
        raise SystemExit(f'Share extension compiler exited {result.returncode}; see {log}')
    template = (ROOT / ('LiveWidget/Info.plist' if live else 'ShareExtension/Info.plist')).read_text()
    for key, value in {'PRODUCT_BUNDLE_IDENTIFIER': 'com.personal.LinkVideo.Live' if live else 'com.personal.LinkVideo.Share', 'PRODUCT_MODULE_NAME': 'DouCunShare',
                       'MARKETING_VERSION': VERSION, 'CURRENT_PROJECT_VERSION': str(BUILD)}.items():
        template = template.replace('$(' + key + ')', value)
    info = plistlib.loads(template.encode())
    info['UIDeviceFamily'] = [1, 2]
    info['CFBundleSupportedPlatforms'] = ['iPhoneOS']
    extension.joinpath('Info.plist').write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))


def build_direct_swiftc(app, log, *, compat=False):
    """Compile this dependency-free target when Xcode's build services are unavailable."""
    developer = Path(os.environ['DEVELOPER_DIR'])
    compiler = developer / 'Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc'
    sdk = (developer / 'Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS.sdk').resolve()
    sources = sorted((ROOT / 'DouCun').rglob('*.swift'))
    # Require exactly the target's current source files, including every project reference.
    project = json.loads(run(['plutil', '-convert', 'json', '-o', '-', str(ROOT / 'DouCun.xcodeproj/project.pbxproj')]))
    objects = project['objects']
    target = next(value for value in objects.values() if value.get('isa') == 'PBXNativeTarget' and value.get('name') == APP_NAME)
    phase = next(objects[item] for item in target['buildPhases'] if objects[item]['isa'] == 'PBXSourcesBuildPhase')
    expected = [objects[objects[item]['fileRef']]['path'] for item in phase['files']]
    assert sorted(path.name for path in sources) == sorted(expected)
    app.mkdir(parents=True, exist_ok=True)
    command = [str(compiler), '-sdk', str(sdk), '-target', 'arm64-apple-ios16.0',
               '-swift-version', '5', '-O', '-whole-module-optimization', '-parse-as-library',
               '-module-name', APP_NAME, '-emit-executable',
               '-module-cache-path', str(app.parent / 'ModuleCache'),
               '-Xlinker', '-platform_version', '-Xlinker', 'ios',
               '-Xlinker', '16.0', '-Xlinker', '18.2',
               '-Xlinker', '-no_adhoc_codesign', '-Xlinker', '-rpath',
               '-Xlinker', '@executable_path/Frameworks', '-Xlinker', '-dead_strip',
               *(['-D', 'DOUCUN_COMPAT'] if compat else []),
               *map(str, sources), '-o', str(app / APP_NAME)]
    with log.open('w') as output:
        result = subprocess.run(command, cwd=ROOT, stdout=output, stderr=subprocess.STDOUT)
    if result.returncode:
        raise SystemExit(f'Swift compiler exited {result.returncode}; no IPA packaged. See {log}')
    template = (ROOT / 'DouCun/Resources/Info.plist').read_text()
    for key, value in {'DEVELOPMENT_LANGUAGE': 'zh-Hans', 'EXECUTABLE_NAME': APP_NAME,
                       'PRODUCT_BUNDLE_IDENTIFIER': 'com.personal.LinkVideo', 'PRODUCT_NAME': APP_NAME,
                       'MARKETING_VERSION': VERSION, 'CURRENT_PROJECT_VERSION': str(BUILD)}.items():
        template = template.replace('$(' + key + ')', value)
    assert '$(' not in template
    info = plistlib.loads(template.encode())
    if compat:
        info.pop('NSSupportsLiveActivities', None)
    info.update({'MinimumOSVersion': '16.0', 'CFBundleSupportedPlatforms': ['iPhoneOS'],
                 'UIDeviceFamily': [1, 2]})
    (app / 'Info.plist').write_bytes(plistlib.dumps(info, fmt=plistlib.FMT_BINARY))
    (app / 'PkgInfo').write_bytes(b'APPL????')
    for name in ['VideoProbe.js', 'MediaCapture.js', 'Guide.html', 'Guide.jpg']:
        shutil.copy2(ROOT / 'DouCun/Resources' / name, app / name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--bundle-icons', action='store_true')
    parser.add_argument('--direct-swiftc', action='store_true',
                        help='Compile the dependency-free Release target with the Xcode Swift compiler directly; requires --bundle-icons.')
    parser.add_argument('--skip-build', action='store_true', help='Package a previously verified build if its source fingerprint is unchanged.')
    parser.add_argument('--local-only', action='store_true', help='Do not publish this build.')
    parser.add_argument('--output-dir', type=Path, default=ROOT / 'dist')
    parser.add_argument('--compat', action='store_true', help='Local test IPA without Live Activities. Requires --local-only --direct-swiftc --bundle-icons.')
    args = parser.parse_args()
    if args.compat:
        global BUILD
        if not args.local_only or not args.direct_swiftc or args.skip_build:
            parser.error('compatibility builds require a clean direct local build')
        BUILD = str(BUILD) + '.1'
        args.output_dir = args.output_dir / 'compat'

    if args.direct_swiftc and not args.bundle_icons:
        parser.error('--direct-swiftc requires --bundle-icons')
    import publish_release
    publish_release.review_errors()
    subprocess.run(['python3', str(ROOT / 'scripts/test-regression.py'), '--release'], cwd=ROOT, check=True)
    os.environ.setdefault('DEVELOPER_DIR', '/Applications/Xcode.app/Contents/Developer')
    LOGS.mkdir(exist_ok=True)
    mode = 'direct-swiftc' if args.direct_swiftc else ('bundle-icons' if args.bundle_icons else 'catalog')
    if args.compat:
        mode += '-compat'
    derived = ROOT / ('.build-release-doucun-' + mode)
    app = derived / 'Build/Products/Release-iphoneos/DouCun.app'
    receipt = LOGS / ('release-receipt-' + mode + '.json')
    fingerprint = source_fingerprint()
    if args.skip_build:
        previous = json.loads(receipt.read_text())
        assert previous['sourceFiles'] == fingerprint, 'Source changed; build again.'
        verified = verify_app(app, compat=args.compat)
        assert previous['artifact'] == verified, 'Build product changed; build again.'
    elif args.direct_swiftc:
        log = LOGS / 'release-direct-swiftc.log'
        print('Compiling Release arm64 with Xcode Swift compiler; log:', log, flush=True)
        if args.compat and app.exists():
            shutil.rmtree(app)
        build_direct_swiftc(app, log, compat=args.compat)
        build_share_extension(app, Path(os.environ['DEVELOPER_DIR']))
        if not args.compat:
            build_share_extension(app, Path(os.environ['DEVELOPER_DIR']), live=True)
        install_bundle_icons(app)
        verified = verify_app(app, compat=args.compat)
        receipt.write_text(json.dumps({'sourceFiles': fingerprint, 'artifact': verified, 'iconMode': mode}, indent=2) + '\n')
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
            raise SystemExit('\n'.join(lines[-12:]) + f'\nBuild exited {result.returncode}; no IPA packaged. See ' + str(log))
        if args.bundle_icons:
            install_bundle_icons(app)
        verified = verify_app(app, compat=args.compat)
        receipt.write_text(json.dumps({'sourceFiles': fingerprint, 'artifact': verified, 'iconMode': mode}, indent=2) + '\n')
    output = args.output_dir.resolve()
    automatic = publish_release.STATE.exists() and not args.local_only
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
    if args.compat:
        subprocess.run(['python3', str(ROOT / 'scripts/test-compat-ipa.py'), str(ipa)], check=True)
        (output / 'SHA256SUMS.txt').write_text(digest(ipa) + '  ' + ipa.name + '\n')
        print(ipa)
        return
    info_path = ROOT / 'BUILD-INFO.json'
    build_info = json.loads(info_path.read_text())
    build_info.update(verified)
    build_info.update({'newIPAProduced': True, 'ipaSHA256': digest(ipa),
                       'iconPackaging': 'bundle-icons' if args.bundle_icons else 'catalog',
                       'buildEngine': 'direct-swiftc' if args.direct_swiftc else 'xcodebuild',
                       'iconSourceSHA256': digest(ICON), 'sourceFingerprint': fingerprint})
    if automatic:
        build_info['distribution'] = {'directory': f'releases/v{VERSION}-build{BUILD}', 'method': 'repository-files'}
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
                      'verification': verified, 'iconPackaging': build_info['iconPackaging'], 'buildEngine': build_info['buildEngine']}, ensure_ascii=False, indent=2))

    if publish_release.STATE.exists():
        publish_release.desktop_copy(ipa)
    if automatic:
        publish_release.push(publish_release.prepare(output, VERSION, BUILD))


if __name__ == '__main__':
    main()
