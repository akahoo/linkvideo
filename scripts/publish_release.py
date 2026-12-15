"""Optional, project-local publication of verified unsigned DouCun builds."""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
STATE = ROOT / '.validation' / 'auto-publish.json'
PENDING = STATE.with_name('pending-release.json')
REMOTE = 'https://github.com/akahoo/linkvideo.git'


def blob(data):
    return hashlib.sha1(b'blob %d\0' % len(data) + data).hexdigest()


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
