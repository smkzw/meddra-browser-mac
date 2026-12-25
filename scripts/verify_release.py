#!/usr/bin/env python3
"""Read-only source integrity check and mounted, isolated native app smoke test."""
import argparse
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time
from build_release import scan

ROOT = Path(__file__).resolve().parents[1]
p = argparse.ArgumentParser(description=__doc__)
p.add_argument('dictionary_root', type=Path)
a = p.parse_args()
files = []
for folder, dirs, names in os.walk(a.dictionary_root):
    dirs[:] = [n for n in dirs if not n.startswith('.') and not (Path(folder)/n/'.git').exists() and not (Path(folder)/n).is_symlink()]
    files += [Path(folder)/n for n in names if n.lower().endswith('.asc')]
def snapshot():
    return {str(p):(p.stat().st_size,p.stat().st_mtime_ns,hashlib.sha256(p.read_bytes()).hexdigest()) for p in files}
def run(*args, **kwargs):
    return subprocess.run(list(map(str,args)), check=True, **kwargs)
before = snapshot()
try:
    with tempfile.TemporaryDirectory(prefix='meddra-m4-verify-',dir='/tmp') as temp:
        work = Path(temp); os.chmod(work,0o700)
        dictionary=work/'dictionary';dictionary.mkdir()
        for source in files:
            target=dictionary/source.relative_to(a.dictionary_root)
            target.parent.mkdir(parents=True,exist_ok=True);shutil.copy2(source,target)
        mount = work/'volume'; mount.mkdir()
        run('hdiutil','attach',ROOT/'dist/meddra-browser-mac.dmg','-mountpoint',mount,'-nobrowse')
        try:
            scan(mount)
            evidence = ROOT/'build/m4-evidence'; evidence.mkdir(parents=True, exist_ok=True)
            shutil.copy2(mount/'安装指引.pdf', evidence/'guide.pdf')
            shutil.copy2(mount/'.background/background.png', evidence/'background.png')
            app = mount/'MedDRA Browser Mac.app'
            run('python3', ROOT/'scripts/verify_icon.py', app)
            assert (mount/'安装指引.pdf').read_bytes().startswith(b'%PDF')
            assert os.readlink(mount/'Applications') == '/Applications'
            assert (mount/'.DS_Store').is_file()
            run('codesign','--verify','--deep','--strict',app)
            copy = work/app.name; shutil.copytree(app,copy)
            executable = copy/'Contents/MacOS/MedDRAApp'
            env = dict(os.environ, MEDDRA_SOURCE_ROOT=str(dictionary), MEDDRA_INITIAL_VERSION='29.1',
                       MEDDRA_CACHE_DIR=str(work/'cache'), MEDDRA_EPHEMERAL_PREFS='1', MEDDRA_NO_ACTIVATE='1',
                       MEDDRA_SMOKE_TEST='1', MEDDRA_INITIAL_QUERY='xmz')
            run(executable,'--verify-resources',env=env,cwd=work,timeout=30)
            with (work/'app.log').open('w') as log:
                process = subprocess.Popen([str(executable)],cwd=work,env=env,stdout=log,stderr=log)
                try:
                    deadline = time.monotonic()+120
                    while time.monotonic()<deadline:
                        assert process.poll() is None, (work/'app.log').read_text()
                        text = (work/'app.log').read_text()
                        if 'MEDDRA_SMOKE_READY version=29.1' in text:
                            print(text,flush=True)
                            assert list((work/'cache').glob('*.mdx2'))
                            print(f'ISOLATED_APP_ALIVE pid={process.pid}',flush=True)
                            break
                        time.sleep(.5)
                    else: raise RuntimeError('App did not load dictionary within 120 seconds: '+text)
                finally:
                    process.terminate()
                    try: process.wait(timeout=10)
                    except subprocess.TimeoutExpired: process.kill(); process.wait()
                    print('ISOLATED_APP_EXITED',process.returncode,flush=True)
        finally:
            run('hdiutil','detach',mount)
    print('TEMP_CACHE_REMOVED',not work.exists())
finally:
    assert snapshot()==before, 'SOURCE INTEGRITY FAILED'
    print('SOURCE_READONLY_VERIFIED',len(files),'ASC hashes, size, mtime unchanged')
