#!/usr/bin/env python3
"""Compile and exercise the app's Foundation downloader with local URLProtocol responses."""
from pathlib import Path
import argparse
import json
import os
import platform
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--video', type=Path, help='Optional local MP4/MOV fixture; otherwise use a synthetic container header.')
    parser.add_argument('--output', type=Path, default=ROOT / '.validation/download-manager-result.json')
    args = parser.parse_args()
    if args.video and not args.video.is_file():
        parser.error('--video must be an existing local file')
    developer = Path(os.environ.get('DEVELOPER_DIR', '/Applications/Xcode.app/Contents/Developer'))
    compiler = developer / 'Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc'
    sdk = developer / 'Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk'
    args.output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='doucun-downloader-') as folder:
        executable = Path(folder) / 'harness'
        command = [str(compiler), '-sdk', str(sdk), '-swift-version', '5', '-parse-as-library',
                   '-target', platform.machine() + '-apple-macos13.0',
                   *map(str, sorted((ROOT / 'DouCun/Core').glob('*.swift'))),
                   str(ROOT / 'DouCun/App/DownloadManager.swift'),
                   str(ROOT / 'Tests/DownloadManagerHarness.swift'), '-o', str(executable)]
        subprocess.run(command, cwd=ROOT, check=True)
        command = [str(executable)]
        if args.video:
            command += ['--video', str(args.video.resolve())]
        result = subprocess.run(command, cwd=ROOT, capture_output=True, text=True, timeout=35)
        if result.returncode:
            raise SystemExit(result.stderr + result.stdout)
        report = json.loads(result.stdout)
        args.output.write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n')
        print(f"PASS: {report['casesPassed']} native DownloadManager checks with local URLProtocol responses.")
        print('No live website or Photos transaction was exercised. Report:', args.output)


if __name__ == '__main__':
    main()
