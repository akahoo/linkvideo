#!/usr/bin/env python3
"""Verify still+audio MP4s and Photos behavior using only local QA fixtures.

Uses the test-owned DouCun Image Audio QA simulator. Never connects a phone or
fetches a remote audio file. A generated PCM tone makes audible-output checks
repeatable without shipping private media or asking for Photos read permission.
"""
from pathlib import Path
import argparse, importlib.util, json, math, os, plistlib, sqlite3, struct, subprocess, time, wave
ROOT = Path(__file__).resolve().parents[1]
LOGS = ROOT / '.validation'
NAME = 'DouCun Image Audio QA'
BUNDLE = 'com.personal.LinkVideo'

def sim(*args, check=True):
    r = subprocess.run(['xcrun', 'simctl', *args], text=True, capture_output=True)
    if check and r.returncode: raise RuntimeError('simctl '+args[0]+': '+r.stderr[-1000:])
    return r.stdout.strip()

def main():
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--photo', type=Path, required=True)
    args=parser.parse_args(); assert args.photo.is_file()
    os.environ.setdefault('DEVELOPER_DIR','/Applications/Xcode.app/Contents/Developer'); LOGS.mkdir(exist_ok=True)
    spec=importlib.util.spec_from_file_location('qa', ROOT/'scripts/run-simulator-qa.py')
    qa=importlib.util.module_from_spec(spec); spec.loader.exec_module(qa); app=qa.build()
    info=plistlib.loads((app/'Info.plist').read_bytes())
    devices=json.loads(sim('list','devices','available','--json'))['devices']
    matches=[d for group in devices.values() for d in group if d['name']==NAME]
    if matches:
        assert len(matches)==1; device=matches[0]['udid']
    else:
        ios=[r for r in json.loads(sim('list','runtimes','--json'))['runtimes'] if r.get('isAvailable') and r['identifier'].startswith('com.apple.CoreSimulator.SimRuntime.iOS-')]
        runtime=sorted(ios,key=lambda r:tuple(int(x) for x in r['version'].split('.')))[-1]
        device=sim('create',NAME,'com.apple.CoreSimulator.SimDeviceType.iPhone-16',runtime['identifier'])
    if not matches or matches[0]['state']!='Booted':sim('boot',device)
    results=[]
    try:
        sim('bootstatus',device,'-b'); sim('uninstall',device,BUNDLE,check=False); sim('install',device,str(app))
        sim('privacy',device,'grant','photos-add',BUNDLE)
        container=Path(sim('get_app_container',device,BUNDLE,'data')); docs=container/'Documents';docs.mkdir(exist_ok=True)
        subprocess.run(['/usr/bin/sips','-s','format','jpeg',str(args.photo.resolve()),'--out',str(docs/'livephoto-test.jpg')],check=True,stdout=subprocess.DEVNULL)
        with wave.open(str(docs/'image-audio-test.wav'),'wb') as out:
            out.setnchannels(1);out.setsampwidth(2);out.setframerate(48000)
            out.writeframes(b''.join(struct.pack('<h',int(10000*math.sin(2*math.pi*(440 if i<48000 else 880)*i/48000))) for i in range(48000*7)))
        database=Path.home()/'Library/Developer/CoreSimulator/Devices'/device/'data/Media/PhotoData/Photos.sqlite'
        report=docs/'validation-state.json'
        def counts():
            with sqlite3.connect('file:'+str(database)+'?mode=ro',uri=True) as connection:
                r=connection.execute('SELECT count(*),sum(CASE WHEN ZKIND=1 THEN 1 ELSE 0 END) FROM ZASSET').fetchone()
                return tuple(int(x or 0) for x in r)
        def read():
            try:return json.loads(report.read_text())
            except (FileNotFoundError,json.JSONDecodeError):return {}
        def wait(predicate,timeout=65):
            deadline=time.monotonic()+timeout
            while time.monotonic()<deadline:
                state=read()
                if state and predicate(state):return state
                time.sleep(.1)
            raise RuntimeError('Timed out: '+json.dumps(read(),ensure_ascii=False))
        def launch(scenario,*extra):
            print('Starting QA: '+scenario,flush=True)
            sim('terminate',device,BUNDLE,check=False)
            report.unlink(missing_ok=True)
            sim('launch',device,BUNDLE,'--test-report','--test-image-audio-scenario',scenario,'--test-manual-input','local fixture',*extra)
        def done():
            return wait(lambda s: not s['busy'] and (s['saveRequests']==1 or s['imageAudioDuration']>0) and not s['waitingToResume'])
        def movie(state,before,label,expected_seconds=2.5):
            assert not state['error'] and state['savedThisOperation']==1,state
            assert state['imageAudioTracks']>0 and abs(state['imageAudioDuration']-expected_seconds)<.15,state
            assert state['imageAudioPeak']>.01,state
            assert counts()==(before[0]+1,before[1]+1),(counts(),before)
            assert state['temporaryMediaCount']==0 and not state['backgroundTaskActive'],state
            results.append({'case':label,'duration':state['imageAudioDuration'],'audioTracks':state['imageAudioTracks'],'decodedAudioPeak':state['imageAudioPeak'],'newVideoAssets':1})
            print('PASS: '+label,flush=True)
        launch('missing'); missing=done(); baseline=counts()
        assert missing['error'] and missing['imageAudioFallbackPending'] and missing['savedThisOperation']==0,missing
        results.append({'case':'missing-audio','savedAssets':0,'explicitChoiceRequired':True});print('PASS: missing audio prompts without saving a silent image.',flush=True)
        launch('static-only','--test-confirm-static-image')
        still=wait(lambda s:not s['busy'] and s['savedThisOperation']==1 and not s['imageAudioFallbackPending'])
        assert counts()==(baseline[0]+1,baseline[1]) and still['temporaryMediaCount']==0,still
        results.append({'case':'explicit-static-fallback','newPhotoAssets':1});print('PASS: explicit static fallback saves exactly one photo.',flush=True)
        before=counts();launch('old-static-upgrade');movie(done(),before,'old-static-upgrade')
        before=counts();launch('valid');movie(done(),before,'still-audio-movie')
        before=counts();launch('full-audio');movie(done(),before,'full-track-no-three-second-cut',7)
        before=counts();launch('valid');duplicate=done()
        assert counts()==before and duplicate['skippedThisOperation']==1 and duplicate['imageAudioDuration']==0,duplicate
        results.append({'case':'duplicate','assetIncrease':0});print('PASS: duplicate soundtrack movie is skipped.',flush=True)
        before=counts();launch('album');album=done()
        assert counts()==(before[0]+2,before[1]) and album['savedThisOperation']==2 and album['imageAudioDuration']==0,album
        results.append({'case':'multiple-photos','newPhotoAssets':2});print('PASS: multiple photos remain ordinary photos.',flush=True)
        before=counts();launch('failure','--test-audio-failure');failure=done()
        assert failure['error'] and failure['imageAudioFallbackPending'] and counts()==before and failure['temporaryMediaCount']==0,failure
        results.append({'case':'invalid-audio','assetIncrease':0,'explicitChoiceRequired':True});print('PASS: invalid audio never produces a silent video or photo.',flush=True)
        before=counts();launch('background','--test-await-background','--test-transfer-delay','2')
        wait(lambda s:s['busy'] and bool(s['albumItems']));sim('launch',device,'com.apple.Preferences')
        background=done();assert background['applicationState']==2,background;movie(background,before,'background-composition')
        for scenario in ['expiry','restart']:
            before=counts();launch(scenario,'--test-await-background','--test-transfer-delay','3','--test-background-expire-after','1')
            wait(lambda s:s['busy'] and bool(s['albumItems']));sim('launch',device,'com.apple.Preferences')
            paused=wait(lambda s:not s['busy'] and s['waitingToResume'])
            assert paused['pendingSaveKeys'][0].startswith('v3:') and counts()==before,paused
            if scenario=='restart':
                sim('terminate',device,BUNDLE);report.unlink(missing_ok=True)
                sim('launch',device,BUNDLE,'--test-report','--test-image-audio-scenario',scenario,'--test-manual-input','local fixture')
            else:sim('launch',device,BUNDLE)
            movie(done(),before,scenario+'-recovery')
        output={'version':info['CFBundleShortVersionString'],'build':info['CFBundleVersion'],'device':NAME,'udid':device,'casesPassed':len(results),'networkUsed':False,'audioFixtureSeconds':7,'expectedMovieSeconds':2.5,'photosReadPermissionRequired':False,'results':results}
        (LOGS/'image-audio-result.json').write_text(json.dumps(output,ensure_ascii=False,indent=2)+'\n');print(json.dumps(output,ensure_ascii=False),flush=True)
    except Exception:
        sim('io',device,'screenshot',str(LOGS/'image-audio-failure.png'),check=False)
        raise
    finally:sim('shutdown',device,check=False)

if __name__=='__main__':main()
