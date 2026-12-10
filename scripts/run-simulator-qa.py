#!/usr/bin/env python3
"""Build and run isolated simulator QA. Never operates on a physical iPhone.

Provide --photo and --video for local test media; these are test fixtures, not
motion recovered from a Douyin link. --build-only needs no running simulator.
"""
from pathlib import Path
import argparse
import hashlib
import json
import os
import plistlib
import sqlite3
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1]
LOGS = ROOT / '.validation'
BUNDLE = 'com.personal.LinkVideo'
QA_NAME = 'LinkVideo QA build 8'


def sim(*arguments):
    result = subprocess.run(['xcrun', 'simctl', *arguments], text=True, capture_output=True)
    if result.returncode:
        raise RuntimeError('simctl ' + arguments[0] + ' failed: ' + result.stderr[-1400:])
    return result.stdout.strip()


def build():
    info = plistlib.loads((ROOT / 'LinkVideo/Resources/Info.plist').read_bytes())
    info['NSPhotoLibraryUsageDescription'] = '仅限隔离模拟器：读取刚创建的测试资产，确认实况照片类型。'
    qa_plist = LOGS / 'QA-Info.plist'
    qa_plist.write_bytes(plistlib.dumps(info))
    derived = ROOT / '.build-simulator-qa'
    command = ['xcodebuild', '-project', 'LinkVideo.xcodeproj', '-scheme', 'LinkVideo',
               '-configuration', 'Debug', '-sdk', 'iphonesimulator', '-destination', 'generic/platform=iOS Simulator',
               '-derivedDataPath', str(derived), 'CODE_SIGNING_ALLOWED=NO', 'CODE_SIGNING_REQUIRED=NO',
               'EXCLUDED_SOURCE_FILE_NAMES=Assets.xcassets', 'ASSETCATALOG_COMPILER_APPICON_NAME=',
               'ASSETCATALOG_COMPILER_GENERATE_ASSET_SYMBOLS=NO', 'INFOPLIST_FILE=' + str(qa_plist), 'build']
    log = LOGS / 'simulator-qa-build.log'
    print('Building simulator Debug QA; log:', log, flush=True)
    with log.open('w') as output:
        result = subprocess.run(command, cwd=ROOT, stdout=output, stderr=subprocess.STDOUT)
    if result.returncode:
        raise RuntimeError('Simulator build failed; see ' + str(log))
    app = derived / 'Build/Products/Debug-iphonesimulator/LinkVideo.app'
    actual = plistlib.loads((app / 'Info.plist').read_bytes())
    assert actual.get('NSPhotoLibraryUsageDescription')
    assert actual['CFBundleVersion'] == '8'
    return app


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--build-only', action='store_true')
    parser.add_argument('--photo', type=Path)
    parser.add_argument('--video', type=Path)
    args = parser.parse_args()
    os.environ.setdefault('DEVELOPER_DIR', '/Applications/Xcode.app/Contents/Developer')
    LOGS.mkdir(exist_ok=True)
    if not args.build_only:
        if not args.photo or not args.video or not args.photo.is_file() or not args.video.is_file():
            parser.error('Provide existing --photo and --video local test files, or use --build-only.')
        devices = json.loads(sim('list', 'devices', 'available', '--json'))['devices']
        matching = [d for group in devices.values() for d in group if d['name'] == QA_NAME]
        if matching:
            device = matching[0]['udid']
        else:
            runtimes = json.loads(sim('list', 'runtimes', '--json'))['runtimes']
            ios = [r for r in runtimes if r.get('isAvailable') and r['identifier'].startswith('com.apple.CoreSimulator.SimRuntime.iOS-')]
            assert ios, 'No available iOS simulator runtime.'
            runtime = sorted(ios, key=lambda r: tuple(int(x) for x in r['version'].split('.')))[-1]
            device = sim('create', QA_NAME, 'com.apple.CoreSimulator.SimDeviceType.iPhone-16', runtime['identifier'])
        # The named device is test-owned. No existing personal device is accepted.
        if not any(d['udid'] == device and d.get('state') == 'Booted' for group in devices.values() for d in group):
            sim('boot', device)
        sim('bootstatus', device, '-b')
    app = build()
    if args.build_only:
        print('PASS: simulator QA build and separate read-permission declaration:', app)
        return
    sim('install', device, str(app))
    container = Path(sim('get_app_container', device, BUNDLE, 'data'))
    documents = container / 'Documents'
    documents.mkdir(exist_ok=True)
    subprocess.run(['/usr/bin/sips', '-s', 'format', 'jpeg', str(args.photo.resolve()),
                    '--out', str(documents / 'livephoto-test.jpg')], check=True, capture_output=True)
    (documents / 'livephoto-test.mov').write_bytes(args.video.read_bytes())
    ledger = container / 'Library/Application Support/LinkVideo/album-save-ledger.json'
    # Start a fresh ledger in this test-owned device, retaining any other files.
    if ledger.exists():
        ledger.rename(ledger.with_name('album-save-ledger-before-qa-' + str(time.time_ns()) + '.json'))
    for permission in ['photos', 'photos-add']:
        sim('privacy', device, 'grant', permission, BUNDLE)
    report_path = documents / 'validation-state.json'

    def launch(*arguments):
        stamp = time.time_ns()
        sim('launch', '--terminate-running-process', device, BUNDLE, '--test-report', *arguments)
        deadline = time.monotonic() + 150
        while time.monotonic() < deadline:
            if report_path.exists() and report_path.stat().st_mtime_ns >= stamp:
                try:
                    report = json.loads(report_path.read_text())
                except (OSError, ValueError):
                    report = None
                if report and not report.get('busy') and (report.get('saveRequests') == 1 or report.get('livePhotoTestResult') != 'not-run'):
                    assert report['temporaryMediaCount'] == 0
                    return report
            time.sleep(0.25)
        raise RuntimeError('Timed out waiting for completed QA report.')

    paired = launch('--test-livephoto-pair')
    (LOGS / 'qa-photoLive-public-api.json').write_text(json.dumps(paired, ensure_ascii=False, indent=2) + '\n')
    assert paired['testReadPhotosAuthorization'] == 3, 'QA read permission was not authorized; this is not a pairing failure.'
    assert paired['verifiedPhotoLiveSubtype'] and set(paired['livePhotoResourceTypes']) >= {1, 9}
    assert paired['livePhotoTestResult'] == 'saved-and-photoLive-verified' and not paired['error']
    database = Path.home() / 'Library/Developer/CoreSimulator/Devices' / device / 'data/Media/PhotoData/Photos.sqlite'

    def counts():
        with sqlite3.connect('file:' + str(database) + '?mode=ro', uri=True) as connection:
            row = connection.execute('SELECT count(*),sum(CASE WHEN ZKIND=0 AND ZKINDSUBTYPE=2 THEN 1 ELSE 0 END),sum(CASE WHEN ZKIND=1 THEN 1 ELSE 0 END) FROM ZASSET').fetchone()
        return tuple(int(value or 0) for value in row)

    legacy = documents / 'Videos/qa-preserve-legacy.txt'
    legacy.parent.mkdir(exist_ok=True)
    if not legacy.exists():
        legacy.write_text('QA-only legacy file.\n')
    legacy_hash = hashlib.sha256(legacy.read_bytes()).hexdigest()
    cases = [('live', 'live', (1, 1, 0)), ('live-duplicate', 'live', (0, 0, 0)),
             ('static', 'static', (1, 0, 0)), ('static-duplicate', 'static', (0, 0, 0)),
             ('ordinary-video', 'video', (1, 0, 1)), ('motion-failure', 'fallback', (1, 0, 0)),
             ('motion-failure-retry', 'fallback-repeat', (0, 0, 0)), ('upgrade', 'upgrade', (1, 1, 0)),
             ('cancel', 'cancel', (0, 0, 0)), ('photos-denied', 'video', (0, 0, 0))]
    results = []
    try:
        for label, scenario, expected in cases:
            if label == 'photos-denied':
                for permission in ['photos', 'photos-add']:
                    sim('privacy', device, 'revoke', permission, BUNDLE)
            before = counts()
            report = launch('--test-live-scenario', scenario)
            delta = tuple(b - a for a, b in zip(before, counts()))
            assert delta == expected, (label, delta, expected)
            assert hashlib.sha256(legacy.read_bytes()).hexdigest() == legacy_hash
            if label == 'photos-denied':
                assert report['needsPhotosPermission']
            elif label.startswith('motion-failure'):
                assert report['staticFallbackCount'] == 1 and report['error']
            elif label == 'static-duplicate':
                assert report['resaveConfirmationPending']
            elif label == 'cancel':
                assert '取消' in report['status']
            else:
                assert not report['error']
            results.append({'case': label, 'assetCountDelta': delta, 'report': report})
            print('PASS:', label, delta, flush=True)
    finally:
        for permission in ['photos', 'photos-add']:
            sim('privacy', device, 'grant', permission, BUNDLE)
        (LOGS / 'qa-album-scenarios.json').write_text(json.dumps(results, ensure_ascii=False, indent=2) + '\n')
    print('PASS: public photoLive verification and all 10 isolated Photos scenarios. Local fixtures only.')


if __name__ == '__main__':
    try:
        main()
    except (RuntimeError, AssertionError, subprocess.CalledProcessError) as error:
        raise SystemExit(str(error))
