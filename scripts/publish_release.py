"""Optional, project-local publication of verified unsigned DouCun builds."""
import hashlib
from collections import Counter
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import uuid
import zipfile

ROOT = Path(__file__).resolve().parents[1]
STATE = ROOT / '.validation' / 'auto-publish.json'
PENDING = STATE.with_name('pending-release.json')
REMOTE = 'https://github.com/akahoo/linkvideo.git'


def blob(data):
    return hashlib.sha1(b'blob %d\0' % len(data) + data).hexdigest()


def review_errors():
    """Summarize locally configured reports without printing paths or user links."""
    config = STATE.with_name('report-folder.txt')
    if not config.is_file():
        return
    try:
        folder = Path(config.read_text(encoding='utf-8').strip()).expanduser()
        paths = sorted(folder.iterdir())
    except (OSError, ValueError, UnicodeError):
        print('无法读取本机故障汇总文件夹，请检查同步状态与权限。')
        return
    counts, files, unread = Counter(), 0, 0
    for path in paths:
        if path.suffix.lower() != '.txt' or path.is_symlink():
            continue
        try:
            if not path.is_file() or path.stat().st_size > 2_000_000:
                unread += 1
                continue
            report = path.read_text(encoding='utf-8-sig')
        except (OSError, UnicodeError):
            unread += 1
            continue
        if not report.startswith('DouCun '):
            continue
        files += 1
        for line in report.splitlines():
            group = re.fullmatch(r'.{1,30} / ([\w :\u4e00-\u9fff-]{1,72}) × (\d{1,6}) · 网页回退 .*', line)
            if group:
                counts[group[1]] += int(group[2])
            elif re.match(r'^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d ', line):
                counts['Android'] += 1
    print(f'已读取 {files} 份本机故障汇总，{unread} 份未能读取。', flush=True)
    for reason, count in counts.most_common():
        print(f'{reason} × {count}', flush=True)


def prepare(output, version, build):
    state = json.loads(STATE.read_text())
    if build <= state['build']:
        print('Skipping previously published build', build)
        return
    folder = f'releases/v{version}-build{build}'
    ipa = f'DouCun-v{build}-unsigned.ipa'
    source = f'DouCun-iOS-source-v{build}.zip'
    assets = [ipa, source, 'BUILD-INFO.json', 'SHA256SUMS.txt']
    checksums = ''.join(hashlib.sha256((output / name).read_bytes()).hexdigest() + '  ' + name + '\n'
                        for name in [ipa, source])
    if (output / assets[-1]).read_text() != checksums:
        raise ValueError('Release checksums differ')
    files = {}
    with zipfile.ZipFile(output / source) as archive:
        for item in archive.namelist():
            path = Path(item).relative_to('DouCun')
            if '..' in path.parts or path.is_absolute() or (ROOT / path).resolve() != ROOT / path:
                raise ValueError(item)
            data = archive.read(item)
            if data != (ROOT / path).read_bytes():
                raise ValueError('Source changed: ' + item)
            files[str(path)] = blob(data)
    current = sorted(files)
    for name in assets:
        files[folder + '/' + name] = blob((output / name).read_bytes())
    plan = dict(build=build, version=version, folder=folder, output=str(output), files=files,
                source=current, removed=sorted(set(state['source']) - set(current)), parent=state['commit'])
    PENDING.write_text(json.dumps(plan, indent=2))
    return plan


def desktop_copy(*paths):
    desktop = Path.home() / 'Desktop'
    desktop.mkdir(exist_ok=True)
    for path in paths:
        data = path.read_bytes()
        dest = desktop / path.name
        if dest.exists() and dest.read_bytes() == data:
            continue
        if dest.exists() or dest.is_symlink():
            dest = desktop / (path.stem + '-' + hashlib.sha256(data).hexdigest()[:10] + path.suffix)
        if dest.is_symlink():
            raise ValueError('Unexpected shortcut: ' + str(dest))
        if not dest.exists():
            with dest.open('xb') as stream:
                stream.write(data)
        if dest.read_bytes() != data:
            raise ValueError('Desktop copy mismatch: ' + str(dest))
        print('Desktop:', dest)


def installer_links(readme, pattern):
    prefix = re.escape('https://raw.githubusercontent.com/akahoo/linkvideo/main/')
    return re.findall(r'\(' + prefix + r'releases/([\w.-]+)/(' + pattern + r')\)', readme)


def cleanup_desktop():
    """Retire older DouCun installers only after verifying each published desktop copy."""
    desktop = Path.home() / 'Desktop'
    trash = Path.home() / '.Trash'
    readme = (ROOT / 'README.md').read_text()
    for pattern in (r'DouCun-v([0-9]+)-unsigned\.ipa', r'DouCun-Android-v([0-9]+)\.apk'):
        links = installer_links(readme, pattern)
        if len(links) != 1:
            continue
        folder, name, build = links[0]
        if folder in ('.', '..'):
            continue
        archive = ROOT / ('dist' if name.endswith('.ipa') else 'releases') / folder
        manifest = archive / 'SHA256SUMS.txt'
        current = desktop / name
        if not manifest.is_file() or current.is_symlink() or not current.is_file():
            print('Skipping desktop cleanup, missing release or installer:', name)
            continue
        digest = hashlib.sha256(current.read_bytes()).hexdigest()
        if digest + '  ' + name not in manifest.read_text().splitlines():
            print('Skipping desktop cleanup, checksum mismatch:', name)
            continue
        print('Verified desktop installer:', name)
        for path in desktop.iterdir():
            old = re.fullmatch(pattern, path.name)
            if not old or int(old[1]) >= int(build) or path.is_symlink() or not path.is_file():
                continue
            dest = trash / path.name
            if dest.exists() or dest.is_symlink():
                dest = trash / (path.stem + '-' + uuid.uuid4().hex + path.suffix)
            path.rename(dest)
            print('Moved to Trash:', path.name)


def push(plan, remote=REMOTE):
    if not plan:
        return
    env = dict(os.environ, GIT_TERMINAL_PROMPT='0')
    with tempfile.TemporaryDirectory(prefix='DouCun-publish-') as tmp:
        tmp = Path(tmp).resolve()
        def git(*args):
            return subprocess.check_output(['git', *args], cwd=tmp, env=env, text=True, timeout=120).strip()
        git('clone', '--depth=1', '--branch', 'main', remote, '.')
        if git('rev-parse', 'HEAD') != plan['parent'] or (Path(tmp) / plan['folder']).exists():
            raise RuntimeError('Check remote changes before publishing')
        for name, sha in plan['files'].items():
            path = Path(tmp) / name
            if path.resolve() != path:
                raise ValueError(name)
            local = Path(plan['output']) / path.name if name.startswith('releases/') else ROOT / name
            data = local.read_bytes()
            if blob(data) != sha:
                raise ValueError('Changed since packaging: ' + name)
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(data)
        git('add', '-f', '--', *plan['files'])
        if plan['removed']:
            git('rm', '--', *plan['removed'])
        for name, sha in plan['files'].items():
            if git('rev-parse', ':' + name) != sha:
                raise ValueError('Index mismatch: ' + name)
        git('commit', '-m', '发布 DouCun ' + plan['version'] + '（Build %d）' % plan['build'])
        commit = git('rev-parse', 'HEAD')
        git('push', 'origin', 'HEAD:refs/heads/main')
        if git('ls-remote', 'origin', 'refs/heads/main').split()[0] != commit:
            raise RuntimeError('Remote head verification failed')
        next_state = dict(commit=commit, build=plan['build'], source=plan['source'], tree=git('rev-parse', 'HEAD^{tree}'))
        STATE.write_text(json.dumps(next_state, indent=2))
        PENDING.unlink()
        print('Published', commit)
        cleanup_desktop()


if __name__ == '__main__':
    import sys
    if sys.argv[1:] == ['--review-errors']:
        review_errors()
    if sys.argv[1:] == ['--clean-desktop'] and STATE.is_file() and not PENDING.exists():
        cleanup_desktop()
