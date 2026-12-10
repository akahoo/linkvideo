#!/usr/bin/env python3
"""Exercise background saving with local fixtures in a dedicated iOS simulator.

Never connects to a physical device or uses a Douyin/network fixture. The named
QA simulator is test-owned; only its QA app is reset between complete runs.
"""
from pathlib import Path
import argparse
import importlib.util
import json
import os
import plistlib
import shutil
import sqlite3
import subprocess
import time

ROOT = Path(__file__).resolve().parents[1]
NAME = 'DouCun Background QA'
BUNDLE = 'com.personal.LinkVideo'
LOGS = ROOT / '.validation'


def sim(*args, check=True):
    r = subprocess.run(['xcrun', 'simctl', *args], text=True, capture_output=True)
    if check and r.returncode:
        raise RuntimeError('simctl ' + args[0] + ': ' + r.stderr[-1000:])
    return r.stdout.strip()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--photo', type=Path, required=True)
    parser.add_argument('--video', type=Path, required=True)
    args = parser.parse_args()
    assert args.photo.is_file() and args.video.is_file()
    os.environ.setdefault('DEVELOPER_DIR', '/Applications/Xcode.app/Contents/Developer')
    LOGS.mkdir(exist_ok=True)
    spec = importlib.util.spec_from_file_location('doucun_simulator_qa', ROOT / 'scripts/run-simulator-qa.py')
    qa = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(qa)
    app = qa.build()
    info = plistlib.loads((app / 'Info.plist').read_bytes())
    assert info['CFBundleIdentifier'] == BUNDLE and info.get('NSPhotoLibraryUsageDescription')
    devices = json.loads(sim('list', 'devices', 'available', '--json'))['devices']
    matches = [d for group in devices.values() for d in group if d['name'] == NAME]
    if matches:
        assert len(matches) == 1
        device = matches[0]['udid']
    else:
        runtimes = json.loads(sim('list', 'runtimes', '--json'))['runtimes']
        ios = [r for r in runtimes if r.get('isAvailable') and r['identifier'].startswith('com.apple.CoreSimulator.SimRuntime.iOS-')]
        runtime = sorted(ios, key=lambda r: tuple(int(v) for v in r['version'].split('.')))[-1]
        device = sim('create', NAME, 'com.apple.CoreSimulator.SimDeviceType.iPhone-16', runtime['identifier'])
    if not matches or matches[0]['state'] != 'Booted':
        sim('boot', device)
    try:
        sim('bootstatus', device, '-b')
        # NAME is owned by this test harness; no personal simulator is accepted.
        sim('uninstall', device, BUNDLE, check=False)
        sim('install', device, str(app))
        sim('privacy', device, 'grant', 'photos-add', BUNDLE)
        container = Path(sim('get_app_container', device, BUNDLE, 'data'))
        docs = container / 'Documents'; docs.mkdir(exist_ok=True)
        subprocess.run(['/usr/bin/sips', '-s', 'format', 'jpeg', str(args.photo.resolve()),
                        '--out', str(docs / 'livephoto-test.jpg')], check=True, stdout=subprocess.DEVNULL)
        shutil.copy2(args.video, docs / 'livephoto-test.mov')
        report = docs / 'validation-state.json'
        pending = container / 'Library/Application Support/DouCun/pending-save.json'
        database = Path.home() / 'Library/Developer/CoreSimulator/Devices' / device / 'data/Media/PhotoData/Photos.sqlite'
        results = []

        def asset_count():
            # Read only this harness's dedicated simulator, never a personal library.
            with sqlite3.connect('file:' + str(database) + '?mode=ro', uri=True) as connection:
                return connection.execute('SELECT count(*) FROM ZASSET').fetchone()[0]

        def state():
            try:
                return json.loads(report.read_text())
            except (FileNotFoundError, json.JSONDecodeError):
                return {}

        def wait(predicate, timeout=35):
            deadline = time.monotonic() + timeout
            while time.monotonic() < deadline:
                value = state()
                if value and predicate(value):
                    return value
                time.sleep(.1)
            raise RuntimeError('Timed out: ' + json.dumps(state(), ensure_ascii=False))

        def launch(scenario, *extra):
            sim('terminate', device, BUNDLE, check=False)
            report.unlink(missing_ok=True)
            sim('launch', device, BUNDLE, '--test-report',
                '--test-live-scenario', scenario, '--test-transfer-delay', '3', '--test-await-background',
                '--test-manual-input', 'local fixture', *extra)
            value = wait(lambda s: s['busy'] and bool(s['albumItems']))
            value['qaAssetCount'] = asset_count()
            return value

        def leave():
            sim('launch', device, 'com.apple.Preferences')
            return wait(lambda s: s['applicationState'] == 2)

        def activate():
            sim('launch', device, BUNDLE)

        def done(expected_assets):
            value = wait(lambda s: not s['busy'] and not s['waitingToResume'])
            assert not value['error'] and not value['pendingSaveExists'], value
            assert not value['backgroundTaskActive'] and value['temporaryMediaCount'] == 0, value
            assert asset_count() == expected_assets, (asset_count(), expected_assets, value)
            assert not pending.exists(), 'Completed job must be removed.'
            return value

        for scenario in ['background-image', 'background-video']:
            start = launch(scenario); leave()
            final = done(start['qaAssetCount'] + 1)
            assert final['savedThisOperation'] == 1 and final['applicationState'] == 2, final
            results.append({'case': scenario, 'savedWhileBackgrounded': True, 'assetIncrease': 1})
            print('PASS: ' + scenario + ' completes while app is backgrounded.', flush=True)

        for label, force, restart in [('expiry-resume', False, False),
                                       ('forced-resave-resume', True, False),
                                       ('process-restart-resume', True, True)]:
            extra = ['--test-background-expire-after', '5'] + (['--test-force-resave'] if force else [])
            start = launch('background-batch', *extra); leave()
            paused = wait(lambda s: not s['busy'] and s['waitingToResume'])
            assert len(paused['pendingSaveKeys']) == 2 and pending.exists(), paused
            assert asset_count() == start['qaAssetCount'] + 1, paused
            assert not paused['backgroundTaskActive'] and paused['pendingSaveForce'] == force, paused
            if restart:
                sim('terminate', device, BUNDLE)
                report.unlink(missing_ok=True)
                sim('launch', device, BUNDLE, '--test-report', '--test-live-scenario', 'background-batch',
                    '--test-transfer-delay', '2', '--test-manual-input', 'local fixture')
            else:
                activate()
            final = done(start['qaAssetCount'] + 3)
            assert final['savedThisOperation'] == 2, final
            results.append({'case': label, 'firstItemPreserved': True, 'remainingItems': 2,
                            'totalAssetIncrease': 3, 'duplicateAssets': 0})
            print('PASS: ' + label + ' resumes exactly the two unfinished items.', flush=True)

        start = launch('background-batch', '--test-force-resave', '--test-background-cancel-after', '.5')
        leave()
        final = wait(lambda s: not s['busy'] and not s['pendingSaveExists'])
        assert not final['waitingToResume'] and not pending.exists(), final
        activate()
        wait(lambda s: s['applicationState'] == 0)
        time.sleep(3)
        final = state()
        assert not final['busy'] and not final['pendingSaveExists'], final
        assert asset_count() == start['qaAssetCount'], final
        results.append({'case': 'manual-cancel', 'automaticResume': False, 'assetIncrease': 0})
        print('PASS: explicit cancellation remains cancelled after foreground activation.', flush=True)
        output = {'version': info['CFBundleShortVersionString'], 'build': info['CFBundleVersion'],
                  'device': NAME, 'udid': device, 'networkUsed': False,
                  'actualBackgroundTransition': True, 'expirationInjectedForRepeatability': True,
                  'photosTransactionsVerified': True, 'casesPassed': len(results), 'results': results}
        (LOGS / 'background-save-result.json').write_text(json.dumps(output, ensure_ascii=False, indent=2) + '\n')
        print(json.dumps(output, ensure_ascii=False), flush=True)
    except Exception:
        sim('io', device, 'screenshot', str(LOGS / 'background-save-failure.png'), check=False)
        raise
    finally:
        sim('shutdown', device, check=False)


if __name__ == '__main__':
    main()
