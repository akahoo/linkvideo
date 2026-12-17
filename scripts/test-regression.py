#!/usr/bin/env python3
"""Release checks. Never print captured HTML, URLs, query strings or private file names."""
import argparse
import http.client
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import urllib.request

ROOT = Path(__file__).resolve().parents[1]
CONFIG = ROOT / '.validation/regression/files.json'
KEYS = {'DOUCUN_SAMPLE_HTML', 'DOUCUN_LIVEPHOTO_NETWORK_JSON', 'DOUCUN_SANTABARBARA_NETWORK_JSON',
        'DOUCUN_WEBKIT_GALLERY_JSON', 'DOUCUN_WEBKIT_VIDEO_JSON', 'DOUCUN_GALLERY_HTML', 'DOUCUN_VIDEO_HTML'}
WEB = ['testWebKitGallerySnapshot', 'testWebKitVideoSnapshot']
CASES = WEB + ['testUnavailablePageFixture', 'testSlidesResponseDoesNotExposePairedClips',
               'testMixedSlidesResponsePreservesClipPositions', 'testVisibleErrorPages']


def check_swift(label, env, cases, full=False):
    command = ['swift', 'test', '--disable-sandbox', '-j', '2']
    if not full:
        command += ['--skip-build', '--filter', '|'.join(cases)]
    run = subprocess.run(command, cwd=ROOT, env=env, capture_output=True, text=True, timeout=600)
    output = run.stdout + run.stderr
    passed = re.findall(r"Test Case .*?[ .](test\w+)\]?' passed", output)
    missing = set(cases) - set(passed)
    skipped = re.search(r"Test Case .*?' skipped|\b[1-9]\d* skipped\b", output)
    if run.returncode or skipped or missing or (not full and len(passed) != len(cases)):
        print(f'{label} 未通过，缺少或未通过的指定用例 {sorted(missing)}，跳过标记 {bool(skipped)}', flush=True)
        return False
    print(f'{label} 通过 {len(passed)} 项，未跳过', flush=True)
    return True


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args, **kwargs):
        return None


def check_live(env, files):
    # Only the two fixed canonical page routes from local WebKit captures.
    # Do not forward cookies, credentials, redirects or media URLs.
    client = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())
    success = True
    with tempfile.TemporaryDirectory(prefix='doucun-live-') as folder:
        for kind, route, case in zip(('GALLERY', 'VIDEO'), ('note', 'video'), WEB):
            key = 'DOUCUN_WEBKIT_' + kind + '_JSON'
            try:
                url = json.loads(Path(files[key]).read_text())['url']
                if not re.fullmatch(r'https://m\.douyin\.com/share/' + route + r'/[0-9]{10,24}/?', url):
                    raise ValueError()
                request = urllib.request.Request(url, headers={
                    'User-Agent': 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 Version/17.0 Mobile/15E148 Safari/604.1',
                    'Accept': 'text/html', 'Accept-Encoding': 'identity'})
                limit = 3 * 1024 * 1024
                with client.open(request, timeout=12) as response:
                    if response.status != 200 or response.headers.get_content_type() != 'text/html':
                        raise ValueError()
                    body = response.read(limit + 1)
                if not body or len(body) > limit:
                    raise ValueError()
                capture = Path(folder) / (kind + '.json')
                capture.write_text(json.dumps({'url': url, 'html': body.decode('utf-8')}))
                if not check_swift('实时网页 ' + kind, {**env, key: str(capture)}, [case]):
                    success = False
            except (OSError, ValueError, TypeError, KeyError, http.client.HTTPException, subprocess.TimeoutExpired) as error:
                cause = getattr(error, 'reason', error)
                reason = 'DNS 解析失败' if type(cause).__name__ == 'gaierror' else type(cause).__name__
                print('实时网页', kind, '未验证', reason, getattr(error, 'code', ''), flush=True)
                success = False
    return success


def main():
    parser = argparse.ArgumentParser()
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--live', action='store_true', help='Require both public page checks to pass')
    mode.add_argument('--release', action='store_true', help='Report website availability separately from offline gates')
    args = parser.parse_args()
    env = {k: v for k, v in os.environ.items() if k not in KEYS}
    if not check_swift('离线 Swift', env, CASES, full=True):
        return 1
    files = json.loads(CONFIG.read_text()) if CONFIG.exists() else {}
    files.update({key: os.environ[key] for key in KEYS if key in os.environ})
    if CONFIG.exists() or files:
        if set(files) != KEYS or not all(Path(p).is_file() for p in files.values()):
            print('私有回放配置不完整，请核对七份样本。')
            return 1
        if not check_swift('历史样本回放', {**env, **files}, CASES):
            return 1
    else:
        print('未配置额外的私有样本，已使用脱敏结构。', flush=True)
    for command in (['node', 'scripts/test-video-probe.cjs'], ['node', 'scripts/test-media-capture.cjs'],
                    [sys.executable, 'scripts/validate-config.py'], [sys.executable, 'scripts/test-download-manager.py']):
        result = subprocess.run(command, cwd=ROOT, env=env, capture_output=True, text=True, timeout=900)
        if result.returncode:
            print(command[1], '未通过，请单独运行排查。', flush=True)
            return 1
        print(command[1], '通过', flush=True)
    if args.live or args.release:
        if not files or not check_live(env, files):
            print('实时网页未全部通过，不能据此确认当前网站兼容性。', flush=True)
            if args.live:
                return 2
    return 0


if __name__ == '__main__':
    sys.exit(main())
