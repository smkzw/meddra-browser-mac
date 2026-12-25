#!/usr/bin/env python3
"""Build a locally signed native app, graphical DMG and ZIP; no downloads."""
import argparse
import hashlib
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
from dmg_layout import layout

ROOT = Path(__file__).resolve().parents[1]
DIST = ROOT / 'dist'
NAME = 'MedDRA Browser Mac.app'
CHROME = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'

def run(*args, **kwargs):
    print('+', ' '.join(map(str, args)), flush=True)
    return subprocess.run(list(map(str, args)), check=True, **kwargs)

def scan(folder):
    for p in folder.rglob('*'):
        if p.is_symlink():
            if p.name != 'Applications' or os.readlink(p) != '/Applications':
                raise RuntimeError(f'Unexpected symlink: {p}')
            continue
        if p.name.startswith('._') or '__MACOSX' in p.parts or p.suffix.lower() in {'.asc', '.mdx', '.mdx2', '.sqlite', '.sqlite3'}:
            raise RuntimeError(f'Forbidden payload: {p}')
        if p.is_file():
            content = p.read_bytes()
            if any(path.encode(encoding) in content for path in ('/Users/', '/private/var/folders/', '/var/folders/') for encoding in ('utf-8', 'utf-16le', 'utf-16be')):
                raise RuntimeError(f'Build-machine path leaked: {p}')

def render(source, destination, profile, pdf=False, size='800,560'):
    run(CHROME, '--headless', '--no-sandbox', '--disable-gpu', '--disable-background-networking',
        '--no-first-run', '--no-default-browser-check', f'--user-data-dir={profile}',
        '--no-pdf-header-footer', f'--window-size={size}', '--hide-scrollbars',
        ('--print-to-pdf=' if pdf else '--screenshot=') + str(destination), source.as_uri(),
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if not destination.is_file():
        raise RuntimeError('Chrome rendering failed')

def build(arch):
    run('python3', ROOT / 'scripts/sync_tokens.py', '--check', cwd=ROOT)
    # Debug paths are excluded at compilation, not patched out of signed binaries.
    command = ['swift', 'build', '-c', 'release', '--product', 'MedDRAApp',
               '-Xswiftc', '-gnone', '-Xswiftc', '-debug-prefix-map', '-Xswiftc', f'{ROOT}=/src/MedDRA']
    for target in (['arm64', 'x86_64'] if arch == 'universal' else ['arm64']):
        command += ['--arch', target]
    run(*command, cwd=ROOT)
    result = run(*command[:4], '--show-bin-path', *sum((['--arch', a] for a in (['arm64', 'x86_64'] if arch == 'universal' else ['arm64'])), []), cwd=ROOT, capture_output=True, text=True)
    binary_dir = Path(result.stdout.strip())
    DIST.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(prefix='meddra-release-') as temporary:
        work = Path(temporary); stage = work / 'stage'; stage.mkdir()
        app = stage / NAME; resources = app / 'Contents/Resources'; resources.mkdir(parents=True)
        macos = app / 'Contents/MacOS'; macos.mkdir()
        shutil.copy2(binary_dir / 'MedDRAApp', macos / 'MedDRAApp')
        run('strip', '-S', macos / 'MedDRAApp')
        bundles = [p for p in binary_dir.glob('*.bundle') if 'Tests' not in p.name]
        if not bundles: raise RuntimeError('SwiftPM resource bundle missing')
        for bundle in bundles:
            shutil.copytree(bundle, resources / bundle.name)
        # Xcode SwiftPM accessor uses Bundle.main.resourceURL; verified below in isolation.
        icon_html = work / 'icon.html'
        icon_html.write_text('<style>html,body{margin:0;width:1024px;height:1024px}svg{width:100%;height:100%}</style>' + (ROOT / 'assets/app-icon.svg').read_text())
        icon = work / 'icon.png'; profile = work / 'chrome'
        render(icon_html, icon, profile, size='1024,1024')
        iconset = work / 'AppIcon.iconset'; iconset.mkdir()
        for size in (16, 32, 128, 256, 512):
            for scale in (1, 2):
                run('sips', '-z', size * scale, size * scale, icon, '--out', iconset / f'icon_{size}x{size}{"@2x" if scale == 2 else ""}.png', stdout=subprocess.DEVNULL)
        run('iconutil', '-c', 'icns', iconset, '-o', resources / 'AppIcon.icns')
        info = dict(CFBundleExecutable='MedDRAApp', CFBundleIdentifier='com.smkzw.meddra-browser-mac',
                    CFBundleName='MedDRA Browser Mac', CFBundleDisplayName='MedDRA 智能编码',
                    CFBundlePackageType='APPL', CFBundleShortVersionString='1.0.0', CFBundleVersion='1',
                    LSMinimumSystemVersion='14.0', NSHighResolutionCapable=True, CFBundleIconFile='AppIcon',
                    CFBundleDocumentTypes=[dict(CFBundleTypeName='Clinical Listing and MedDRA Draft',
                        CFBundleTypeRole='Viewer', LSHandlerRank='Alternate', CFBundleTypeExtensions=['xlsx','xlsm','csv','tsv','meddra-draft.json','json'])])
        (app / 'Contents/Info.plist').write_bytes(plistlib.dumps(info))
        run('xattr', '-cr', app)
        run('codesign', '--force', '--deep', '--sign', '-', app)
        run('codesign', '--verify', '--deep', '--strict', app)
        env = dict(os.environ, MEDDRA_EPHEMERAL_PREFS='1', MEDDRA_NO_ACTIVATE='1')
        probe = run(macos / 'MedDRAApp', '--verify-resources', env=env, capture_output=True, text=True, timeout=30)
        if 'MEDDRA_RESOURCES_OK' not in probe.stdout: raise RuntimeError('Resource probe failed')
        print(probe.stdout, flush=True)
        scan(app)
        for file in ('background.html', 'guide.html', 'tokens.css'):
            shutil.copy2(ROOT / 'scripts/dmg' / file, work / file)
        bg = work / 'background.html'
        bg.write_text(bg.read_text().replace('{{layout}}','').replace('{{meta}}', f'1.0.0 · {arch} · macOS 14+'))
        guide = work / 'guide.html'
        guide.write_text(guide.read_text().replace('/Applications/MedDRA 智能编码.app','/Applications/MedDRA Browser Mac.app').replace('{{background}}', (stage / '.background/background.png').as_uri()).replace('{{icon}}', icon.as_uri()))
        (stage / '.background').mkdir()
        render(bg, stage / '.background/background.png', profile)
        render(guide, stage / '安装指引.pdf', profile, pdf=True)
        (stage / 'Applications').symlink_to('/Applications')
        (stage / '放行入口.webloc').write_bytes(plistlib.dumps({'URL':'x-apple.systempreferences:com.apple.preference.security?General'}))
        (stage / '.DS_Store').write_bytes(layout('MedDRA 智能编码', '.background/background.png', {NAME:(150,190), 'Applications':(590,190), '安装指引.pdf':(650,350), '放行入口.webloc':(650,460), '.background':(1000,700)}, (100,100,800,588)))
        scan(stage)
        rw = work / 'install.dmg'; mount = work / 'volume'; mount.mkdir()
        run('hdiutil','create','-srcfolder',stage,'-volname','MedDRA 智能编码','-format','UDRW',rw, stdout=subprocess.DEVNULL)
        dmg = DIST / 'meddra-browser-mac.dmg'; dmg.unlink(missing_ok=True)
        run('hdiutil','convert',rw,'-format','UDZO','-o',dmg,stdout=subprocess.DEVNULL)
        target = DIST / NAME
        if target.exists(): shutil.rmtree(target)
        shutil.copytree(app, target)
        archive = DIST / 'meddra-browser-mac-app.zip'; archive.unlink(missing_ok=True)
        run('ditto','-c','-k','--keepParent','--norsrc',app,archive)
        unpack = work / 'unpack'; run('ditto','-x','-k',archive,unpack)
        scan(unpack)
        run('codesign','--verify','--deep','--strict',unpack / NAME)
        run('lipo','-archs',macos / 'MedDRAApp')
        (DIST / 'SHA256SUMS.txt').write_text(''.join(hashlib.sha256(p.read_bytes()).hexdigest() + '  ' + p.name + '\n' for p in (dmg, archive)))
        for p in (dmg,archive): print(f'ARTIFACT {p.name} bytes={p.stat().st_size}')

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--arch', choices=['arm64','universal'], default='universal')
    build(parser.parse_args().arch)
