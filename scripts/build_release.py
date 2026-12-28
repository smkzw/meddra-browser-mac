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
VERSION = '2.5.1'
BUILD_NUMBER = '9'
CHROME = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome'

def run(*args, **kwargs):
    print('+', ' '.join(map(str, args)), flush=True)
    return subprocess.run(list(map(str, args)), check=True, **kwargs)

# Keep the private hostname out of tracked sources, including this denylist.
FORBIDDEN = ('spark-' + 'a321', 'DGX_HOME_API_KEY', 'DGX 集群', '/v1/systemone', 'sk-')

def scan(folder):
    allowed_shared = ('/Users/Shared/PersonalAppData/MedDRA',)
    for p in folder.rglob('*'):
        if p.is_symlink():
            if p.name != 'Applications' or os.readlink(p) != '/Applications':
                raise RuntimeError(f'Unexpected symlink: {p}')
            continue
        if p.name.startswith('._') or '__MACOSX' in p.parts or p.suffix.lower() in {'.asc', '.mdx', '.mdx2', '.sqlite', '.sqlite3'}:
            raise RuntimeError(f'Forbidden payload: {p}')
        if p.is_file():
            content = p.read_bytes()
            for encoding in ('utf-8', 'utf-16le', 'utf-16be'):
                if any(marker.encode(encoding) in content for marker in FORBIDDEN):
                    raise RuntimeError(f'Forbidden Release marker ({encoding}): {p}')
                scrubbed = content
                for ok in allowed_shared:
                    scrubbed = scrubbed.replace(ok.encode(encoding), b'')
                if any(path.encode(encoding) in scrubbed for path in ('/Users/', '/private/var/folders/', '/var/folders/')):
                    raise RuntimeError(f'Build-machine path leaked: {p}')

def render(source, destination, profile, pdf=False, size='800,560'):
    run(CHROME, '--headless', '--no-sandbox', '--disable-gpu', '--disable-background-networking',
        '--no-first-run', '--no-default-browser-check', f'--user-data-dir={profile}',
        '--no-pdf-header-footer', f'--window-size={size}', '--hide-scrollbars',
        ('--print-to-pdf=' if pdf else '--screenshot=') + str(destination), source.as_uri(),
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    if not destination.is_file():
        raise RuntimeError('Chrome rendering failed')

def build_icon_assets(work, resources):
    icon = work / 'icon.png'; profile = work / 'chrome'
    iconset = work / 'AppIcon.iconset'
    run('swift', ROOT / 'scripts/render_app_icon.swift', ROOT / 'tokens/design-tokens.json', iconset)
    import json
    catalog = work / 'Assets.xcassets'; appicons = catalog / 'AppIcon.appiconset'; appicons.mkdir(parents=True)
    images = []
    for size in (16,32,128,256,512):
        for scale in (1,2):
            filename = f'icon_{size}x{size}{"@2x" if scale == 2 else ""}.png'
            shutil.copy2(iconset / filename, appicons / filename)
            images.append(dict(idiom='mac',size=f'{size}x{size}',scale=f'{scale}x',filename=filename))
    (appicons / 'Contents.json').write_text(json.dumps(dict(images=images,info=dict(version=1,author='xcode'))))
    accent = catalog / 'AccentColor.colorset'; accent.mkdir()
    themes = json.loads((ROOT / 'tokens/design-tokens.json').read_text())['themes']
    colors = []
    for mode in ('light', 'dark'):
        token = themes[mode]['interactive']['primary'].lstrip('#')
        components = {key:f'{int(token[i:i+2],16)/255:.8f}' for key,i in [('red',0),('green',2),('blue',4)]}
        components['alpha']='1.0'
        entry = dict(idiom='universal',color={'color-space':'srgb','components':components})
        if mode == 'dark':
            entry['appearances'] = [dict(appearance='luminosity', value='dark')]
        colors.append(entry)
    (accent / 'Contents.json').write_text(json.dumps(dict(colors=colors,info=dict(version=1,author='xcode'))))
    run('xcrun','actool',catalog,'--compile',resources,'--platform','macosx','--minimum-deployment-target','14.0','--app-icon','AppIcon','--accent-color','AccentColor','--output-partial-info-plist',work / 'asset-info.plist')
    run('iconutil', '-c', 'icns', iconset, '-o', resources / 'AppIcon.icns')
    return icon

def write_bundle_metadata(app):
    for language in ('zh-Hans', 'en'):
        folder = app / 'Contents/Resources' / (language + '.lproj')
        folder.mkdir(parents=True, exist_ok=True)
        (folder / 'InfoPlist.strings').write_text('/* System menu localization */\n', encoding='utf-8')
    info = dict(CFBundleDevelopmentRegion='zh-Hans', CFBundleLocalizations=['zh-Hans', 'en'],
                CFBundleExecutable='MedDRAApp', CFBundleIdentifier='com.smkzw.meddra-browser-mac',
                CFBundleName='MedDRA Browser Mac', CFBundleDisplayName='MedDRA 智能编码',
                CFBundlePackageType='APPL', CFBundleShortVersionString=VERSION, CFBundleVersion=BUILD_NUMBER,
                LSMinimumSystemVersion='14.0', NSHighResolutionCapable=True, CFBundleIconFile='AppIcon', CFBundleIconName='AppIcon',
                CFBundleDocumentTypes=[dict(CFBundleTypeName='Clinical Listing and MedDRA Draft',
                    CFBundleTypeRole='Viewer', LSHandlerRank='Alternate', CFBundleTypeExtensions=['xlsx','xlsm','csv','tsv','meddra-draft.json','json'])])
    (app / 'Contents/Info.plist').write_bytes(plistlib.dumps(info))

def normalize_bundle_permissions(app: Path):
    run('chmod', '-R', 'a+rX', app)
    executable = app / 'Contents/MacOS/MedDRAApp'
    if executable.is_file():
        os.chmod(executable, 0o755)

def verify_bundle_permissions(app: Path):
    for p in [app, *app.rglob('*')]:
        if p.is_symlink():
            continue
        mode = p.stat().st_mode & 0o777
        if p.is_dir():
            if (mode & 0o555) != 0o555:
                raise RuntimeError(f'Directory lacks a+rx ({oct(mode)}): {p}')
        elif p.is_file():
            if (mode & 0o444) != 0o444:
                raise RuntimeError(f'File lacks a+r ({oct(mode)}): {p}')
    executable = app / 'Contents/MacOS/MedDRAApp'
    if executable.is_file() and (executable.stat().st_mode & 0o555) != 0o555:
        raise RuntimeError(f'Executable lacks a+rx: {executable}')

def build(arch):
    run('python3', ROOT / 'scripts/sync_tokens.py', '--check', cwd=ROOT)
    # Keep Release optimization per file. Whole-module codegen on Swift 6.4.4
    # produced a forbidden three-byte sequence in an arm64 instruction.
    # Always scan the signed bytes, including machine code and assets.
    command = ['swift', 'build', '-c', 'release', '--product', 'MedDRAApp',
               '-Xswiftc', '-no-whole-module-optimization', '-Xswiftc', '-gnone', '-Xswiftc', '-debug-prefix-map', '-Xswiftc', f'{ROOT}=/src/MedDRA']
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
        icon = build_icon_assets(work, resources); profile = work / 'chrome'
        write_bundle_metadata(app)
        run('python3', ROOT / 'scripts/verify_icon.py', app)
        normalize_bundle_permissions(app)
        run('xattr', '-cr', app)
        run('codesign', '--force', '--deep', '--sign', '-', app)
        run('codesign', '--verify', '--deep', '--strict', app)
        verify_bundle_permissions(app)
        env = dict(os.environ, MEDDRA_EPHEMERAL_PREFS='1', MEDDRA_NO_ACTIVATE='1')
        probe = run(macos / 'MedDRAApp', '--verify-resources', env=env, capture_output=True, text=True, timeout=30)
        if 'MEDDRA_RESOURCES_OK' not in probe.stdout: raise RuntimeError('Resource probe failed')
        print(probe.stdout, flush=True)
        scan(app)
        from sync_tokens import outputs
        (work / 'tokens.css').write_text(outputs()['scripts/dmg/tokens.css'])
        for file in ('background.html', 'guide.html'):
            shutil.copy2(ROOT / 'scripts/dmg' / file, work / file)
        bg = work / 'background.html'
        bg.write_text(bg.read_text().replace('{{layout}}','').replace('{{meta}}', f'{VERSION} · {arch} · macOS 14+'))
        guide = work / 'guide.html'
        guide.write_text(guide.read_text().replace('/Applications/MedDRA 智能编码.app','/Applications/MedDRA Browser Mac.app').replace('{{background}}', (stage / '.background/background.png').as_uri()).replace('{{icon}}', icon.as_uri()))
        (stage / '.background').mkdir()
        render(bg, stage / '.background/background.png', profile)
        render(guide, stage / '安装指引.pdf', profile, pdf=True)
        (stage / 'Applications').symlink_to('/Applications')
        (stage / '放行入口.webloc').write_bytes(plistlib.dumps({'URL':'x-apple.systempreferences:com.apple.preference.security?General'}))
        (stage / '.DS_Store').write_bytes(layout('MedDRA 智能编码', '.background/background.png', {NAME:(150,190), 'Applications':(590,190), '安装指引.pdf':(650,350), '放行入口.webloc':(650,460), '.background':(1000,700)}, (100,100,800,588)))
        for companion in (stage / '.background', stage / '安装指引.pdf', stage / '放行入口.webloc'):
            run('chmod', '-R', 'a+rX', companion)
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
        verify_bundle_permissions(unpack / NAME)
        run('lipo','-archs',macos / 'MedDRAApp')
        (DIST / 'SHA256SUMS.txt').write_text(''.join(hashlib.sha256(p.read_bytes()).hexdigest() + '  ' + p.name + '\n' for p in (dmg, archive)))
        for p in (dmg,archive): print(f'ARTIFACT {p.name} bytes={p.stat().st_size}')

if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--arch', choices=['arm64','universal'], default='universal')
    build(parser.parse_args().arch)
