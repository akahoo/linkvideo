"""Check the unsigned local compatibility candidate before signing."""
import plistlib
import sys
import zipfile

with zipfile.ZipFile(sys.argv[1]) as z:
    root = 'Payload/DouCun.app/'
    assert z.testzip() is None
    info = plistlib.loads(z.read(root+'Info.plist'))
    assert not any('DouCunLive.appex' in name for name in z.namelist()), 'Live extension still present'
    assert not info.get('NSSupportsLiveActivities')
    assert info['CFBundleIdentifier'] == 'com.personal.LinkVideo'
    assert info['UIBackgroundModes'] == ['processing', 'fetch']
    share = plistlib.loads(z.read(root+'PlugIns/DouCunShare.appex/Info.plist'))
    assert share['CFBundleVersion'] == info['CFBundleVersion']
    assert share['NSExtension']['NSExtensionPointIdentifier'] == 'com.apple.share-services'
    for name in ['DouCun', 'PlugIns/DouCunShare.appex/DouCunShare']:
        assert z.getinfo(root+name).external_attr >> 16 & 0o111
    assert b'ActivityKit.framework' not in z.read(root+'DouCun')
    print('PASS compatibility IPA, build',info['CFBundleVersion'])
