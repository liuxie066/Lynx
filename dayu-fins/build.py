"""Pinned standalone runtime, hash-locked wheels, arm64 signing and relocated smoke."""
import sys
if sys.version_info[:2] != (3, 12):
    raise SystemExit("dayu-fins builds require Python 3.12; select it with DAYU_FINS_BUILD_PYTHON.")

import ast
import re
import tomllib
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tarfile
import time

ROOT = Path(__file__).resolve().parent.parent

def run(*args, **kw):
    return subprocess.run([str(a) for a in args], check=True, **kw)

def digest(path):
    return hashlib.file_digest(path.open('rb'), 'sha256').hexdigest()

def read_version(package_dir):
    tree = ast.parse((package_dir/'src/dayu_fins/__init__.py').read_text())
    version = next(ast.literal_eval(node.value) for node in tree.body
        if isinstance(node, ast.Assign) and any(isinstance(target, ast.Name) and target.id == '__version__' for target in node.targets))
    if not isinstance(version, str) or not re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+', version):
        raise ValueError('dayu-fins version must be a stable three-component version')
    project = tomllib.loads((package_dir/'pyproject.toml').read_text())
    if ('version' in project['project'] or 'version' not in project['project'].get('dynamic', [])
        or project['tool']['setuptools']['dynamic']['version'] != {'attr': 'dayu_fins.__version__'}):
        raise ValueError('pyproject.toml must derive its version from dayu_fins.__version__')
    return version


def validate_tag(tag, version):
    if tag is not None and tag != 'dayu-fins-v'+version:
        raise ValueError('Release tag must equal dayu-fins-v'+version)


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--tier', choices=['light','full'])
    p.add_argument('--print-version', action='store_true')
    p.add_argument('--tag')
    p.add_argument('--cache-dir', type=Path, default=ROOT/'.build/dayu-fins-cache')
    p.add_argument('--output-dir', type=Path, default=ROOT/'.build/dayu-fins-dist')
    p.add_argument('--dayu-wheel', type=Path)
    a = p.parse_args()
    version = read_version(ROOT/'dayu-fins')
    try:
        validate_tag(a.tag or (os.environ.get('GITHUB_REF_NAME') if os.environ.get('GITHUB_REF_TYPE') == 'tag' else None), version)
    except ValueError as error:
        p.error(str(error))
    if a.print_version:
        print(version)
        return
    if not a.tier:
        p.error('--tier is required for builds')
    if os.uname().machine != 'arm64' or os.uname().sysname != 'Darwin':
        p.error('macOS arm64 required')
    lock = json.loads((ROOT/'dayu-fins/runtime-lock.json').read_text())
    cache, out = a.cache_dir.resolve(), a.output_dir.resolve()
    cache.mkdir(parents=True, exist_ok=True); out.mkdir(parents=True, exist_ok=True)
    def fetch(key, filename, supplied=None):
        target = supplied or cache/filename
        if not target.exists():
            run('curl', '-fL', '--retry', '2', '-o', target, lock[key+'Url'])
        if digest(target) != lock[key+'Sha256']:
            raise RuntimeError('SHA256 mismatch: '+target.name)
        return target
    runtime = fetch('python', 'python.tar.gz')
    wheel = fetch('dayu', 'dayu_agent-0.1.4-py3-none-any.whl', a.dayu_wheel)
    stage = out/('stage-'+a.tier)
    if stage.exists(): shutil.rmtree(stage)
    stage.mkdir()
    with tarfile.open(runtime) as archive: archive.extractall(stage, filter='data')
    py = stage/'python/bin/python3'
    env = dict(os.environ, PYTHONDONTWRITEBYTECODE='1', PIP_DISABLE_PIP_VERSION_CHECK='1')
    run(py, '-I', '-B', '-m', 'pip', 'install', '--no-compile', '--require-hashes', '--only-binary=:all:',
        '-r', ROOT/f'dayu-fins/requirements-{a.tier}.lock', env=env)
    run(py, '-I', '-B', '-m', 'pip', 'install', '--no-compile', '--no-deps', wheel, env=env)
    site = stage/'python/lib/python3.12/site-packages'
    shutil.copytree(ROOT/'dayu-fins/src/dayu_fins', site/'dayu_fins', ignore=shutil.ignore_patterns('__pycache__'))
    (stage/'bin').mkdir()
    launcher = stage/'bin/dayu-fins'
    launcher.write_text('#!/bin/sh\nset -eu\nROOT="$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd -P)"\nexec "$ROOT/python/bin/python3" -I -B -m dayu_fins "$@"\n')
    launcher.chmod(0o755)
    shutil.copy(ROOT/'dayu-fins/THIRD_PARTY_NOTICES.md', stage/'ThirdPartyNotices.md')
    # Preserve every installed dependency's distributed license and NOTICE alongside its metadata.
    for pattern in ('pip', 'pip-*.dist-info', 'wheel', 'wheel-*.dist-info'):
        for path in site.glob(pattern): shutil.rmtree(path)
    for path in (stage/'python/bin').iterdir():
        if path.is_file() and not path.is_symlink():
            with path.open('rb') as script:
                if str(stage).encode() in script.read(1024): path.unlink()
    for path in list(stage.rglob('*')):
        if path.is_dir() and path.name in ('__pycache__','tests','test'):
            shutil.rmtree(path, ignore_errors=True)
        elif path.is_file() and path.suffix == '.pyc': path.unlink()
    for path in stage.rglob('*'):
        if not path.is_file() or path.is_symlink(): continue
        with path.open('rb') as binary:
            if binary.read(4) not in (b'\xcf\xfa\xed\xfe', b'\xfe\xed\xfa\xcf', b'\xca\xfe\xba\xbe', b'\xbe\xba\xfe\xca'): continue
        arch = run('lipo','-archs',path,capture_output=True,text=True).stdout.strip()
        if 'arm64' not in arch.split(): raise RuntimeError('Non-arm64 binary: '+str(path))
        if arch != 'arm64':
            thin = path.with_name(path.name+'.thin')
            run('lipo',path,'-thin','arm64','-output',thin); thin.replace(path)
        identity = os.environ.get('CODESIGN_IDENTITY','-')
        signing = ['--timestamp=none'] if identity == '-' else ['--options','runtime','--timestamp']
        run('codesign','--force','--sign',identity,*signing,path,capture_output=True)
        run('codesign','--verify',path,capture_output=True)
        assert run('lipo','-archs',path,capture_output=True,text=True).stdout.strip() == 'arm64'
    # Keep verified upstream provenance, never the local wheel/worktree path.
    for origin in site.glob('*.dist-info/direct_url.json'):
        if origin.parent.name == 'dayu_agent-0.1.4.dist-info':
            origin.write_text(json.dumps({'url': lock['dayuUrl'], 'archive_info': {'hashes': {'sha256': lock['dayuSha256']}}}, sort_keys=True))
        elif json.loads(origin.read_text()).get('url', '').startswith('file:'):
            origin.unlink()
    # pip generates absolute console-script paths; only our relocatable launcher is shipped.
    # Rebuild RECORD entries after pruning/signing so metadata is deterministic and accurate.
    import base64, csv, io
    for record in site.glob('*.dist-info/RECORD'):
        rows = []
        for row in csv.reader(io.StringIO(record.read_text())):
            target = site / row[0]
            if not target.is_file(): continue
            if target == record:
                rows.append([row[0], '', ''])
            else:
                encoded = base64.urlsafe_b64encode(bytes.fromhex(digest(target))).rstrip(b'=').decode()
                rows.append([row[0], 'sha256='+encoded, str(target.stat().st_size)])
        with record.open('w', newline='') as file: csv.writer(file, lineterminator='\n').writerows(rows)
    manifest = dict(schemaVersion=1,protocolVersion=1,version=version,dayuVersion='0.1.4',
        doclingVersion='2.90.0' if a.tier=='full' else None,tier=a.tier,arch='arm64',pythonVersion='3.12.13',
        builtAt=int(os.environ.get('SOURCE_DATE_EPOCH','0')),entrypoint='bin/dayu-fins')
    (stage/'manifest.json').write_text(json.dumps(manifest,sort_keys=True))
    # Rename before smoke: detects accidental absolute build paths.
    relocated = out/('smoke-'+a.tier)
    if relocated.exists(): shutil.rmtree(relocated)
    stage.rename(relocated)
    clean = {'PATH':'/usr/bin:/bin'}
    timings = {}
    for args in [('status',),('tools','list'),('template','--path-only')]:
        start=time.monotonic()
        result=json.loads(run(relocated/'bin/dayu-fins',*args,env=clean,capture_output=True,text=True).stdout)
        timings[' '.join(args)]=time.monotonic()-start
        assert result['ok']
        if args[0]=='status':
            d=result['data']; assert d['doclingAvailable']==(a.tier=='full') and d['doclingCoreAvailable'] and d['socksAvailable']
            assert timings['status'] < 1
    assert not list(relocated.rglob('*.pyc'))
    asset=out/f'dayu-fins-{version}-macos-arm64-{a.tier}.tar.gz'
    # Stable tar metadata and gzip header; byte reproducibility additionally depends on signing toolchain.
    import gzip
    with asset.open('wb') as raw, gzip.GzipFile(filename='',mode='wb',fileobj=raw,mtime=0) as gz, tarfile.open(fileobj=gz,mode='w') as archive:
        def normalize(info):
            info.uid=info.gid=0; info.uname=info.gname=''; info.mtime=0
            return info
        for path in sorted(relocated.iterdir()): archive.add(path,arcname=path.name,filter=normalize)
    sha=digest(asset)
    (out/(asset.name+'.sha256')).write_text(sha+'  '+asset.name+'\n')
    unpacked=sum(p.stat().st_size for p in relocated.rglob('*') if p.is_file())
    entry=dict(fileName=asset.name,sha256=sha,bytes=asset.stat().st_size,unpackedBytes=unpacked,
        estimatedModelBytes=1000000000 if a.tier=='full' else 0,minDiskBytes=4500000000 if a.tier=='full' else 1200000000)
    (out/f'{a.tier}-manifest.json').write_text(json.dumps(dict(manifest,tiers={a.tier:entry})))
    combined = out/f'dayu-fins-{version}-manifest.json'
    tiers = {}
    for tier in ('light','full'):
        part = out/(tier+'-manifest.json')
        if part.exists():
            previous = json.loads(part.read_text())
            if previous['version'] == version: tiers.update(previous['tiers'])
    combined.write_text(json.dumps(dict(schemaVersion=1,protocolVersion=1,version=version,dayuVersion='0.1.4',doclingVersion='2.90.0',arch='arm64',tiers=tiers)))
    assert combined.stat().st_size < 2048
    (out/(combined.name+'.sha256')).write_text(digest(combined)+'  '+combined.name+'\n')
    run('shasum','-a','256','-c',asset.name+'.sha256',cwd=out,capture_output=True)
    (out/f'{a.tier}-smoke.json').write_text(json.dumps(dict(timings=timings,sha256=sha,unpackedBytes=unpacked)))
    print(json.dumps(dict(asset=str(asset),**entry,timings=timings)))

if __name__ == '__main__': main()
