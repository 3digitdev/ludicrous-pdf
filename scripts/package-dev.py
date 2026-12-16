#!/usr/bin/env python3
"""Incrementally assemble the local app without recopying immutable frameworks."""
import hashlib
import json
import os
import plistlib
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

root = Path(__file__).resolve().parents[1]
binary = Path(sys.argv[1]).resolve()
app = root/'dist/Ludic Preview.app'
state_path = root/'tmp/dev-package-state.json'
sparkle = root/'tmp/swift-build/artifacts/sparkle/Sparkle'

def fingerprint(paths):
    entries = []
    for path in paths:
        paths_to_check = [path]
        if path.is_dir() and not path.is_symlink():
            paths_to_check += sorted(path.rglob('*'))
        for entry in paths_to_check:
            info = entry.lstat()
            entries.append((str(entry), info.st_size, info.st_mtime_ns, info.st_mode,
                            os.readlink(entry) if entry.is_symlink() else None))
    return hashlib.sha256(json.dumps(entries).encode()).hexdigest()

def copy_file(source, target):
    target.parent.mkdir(parents=True, exist_ok=True)
    temporary = target.with_name('.'+target.name+'.build')
    shutil.copy2(source, temporary)
    os.replace(temporary, target)

info = plistlib.loads((root/'macos/Info.plist').read_bytes())
info['LudicrousBuildConfiguration'] = 'debug'
info['CFBundleDisplayName'] = info['CFBundleName'] = 'Ludic Preview'
info['CFBundleIdentifier'] += '.preview'
# Keep the preview artwork cached; no icon generation on unchanged builds.
preview = root/'tmp/preview-icon'
preview.mkdir(parents=True, exist_ok=True)
icon_inputs = [root/'assets/AppIcon.png', root/'scripts/build-preview-icon.swift']
icon_stamp = preview/'inputs.sha256'
icon_fingerprint = fingerprint(icon_inputs)
if not all((preview/name).is_file() for name in ['AppIcon.png', 'AppIcon.icns']) or not icon_stamp.exists() or icon_stamp.read_text() != icon_fingerprint:
    subprocess.run(['swift', '-module-cache-path', str(root/'tmp/swift-module-cache'), str(icon_inputs[1]), str(icon_inputs[0]), str(preview/'AppIcon.png')], check=True)
    iconset = preview/'Preview.iconset'
    iconset.mkdir(exist_ok=True)
    for points in [16,32,128,256,512]:
        for scale in [1,2]:
            name = f'icon_{points}x{points}' + ('@2x' if scale == 2 else '') + '.png'
            subprocess.run(['sips','-z',str(points*scale),str(points*scale),str(preview/'AppIcon.png'),'--out',str(iconset/name)],check=True,stdout=subprocess.DEVNULL)
    subprocess.run(['iconutil','-c','icns',str(iconset),'-o',str(preview/'AppIcon.icns')],check=True)
    icon_stamp.write_text(icon_fingerprint)
framework = sparkle/'Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework'
dependencies = [root/'vendor/pdfium/lib/libpdfium.dylib', root/'vendor/pdfium/licenses',
                *[root/'vendor/pdfium'/name for name in ['LICENSE','VERSION','args.gn','ARCHIVE_SHA256']],
                framework, sparkle/'LICENSE']
resources = [root/'macos/Info.plist', preview/'AppIcon.icns',
             root/'assets/AppIcon.png', root/'assets/Rainbow.png', root/'LICENSE', Path(__file__)]
current = {'binary': fingerprint([binary]), 'dependencies': fingerprint(dependencies),
           'resources': fingerprint(resources)}
try:
    previous = json.loads(state_path.read_text())
    installed = plistlib.loads((app/'Contents/Info.plist').read_bytes())
    if installed.get('LudicrousBuildConfiguration') != 'debug': previous = {}
    if not (app/'Contents/MacOS/LudicrousPDF').is_file(): previous = {}
    if not (app/'Contents/_CodeSignature/CodeResources').is_file(): previous = {}
except (OSError, ValueError, plistlib.InvalidFileException):
    previous = {}
if previous == current:
    print(f'Unchanged {app}'); sys.exit(0)

# Assemble a fresh preview bundle when the installed bundle or cache is missing.
staging_root = root/'tmp/app-staging.noindex'
staging_root.mkdir(parents=True, exist_ok=True)
stage = Path(tempfile.mkdtemp(prefix='dev-package.', dir=staging_root))
target = app if previous else stage/'Ludic Preview.app'
try:
    contents = target/'Contents'; assets = contents/'Resources'; frameworks = contents/'Frameworks'
    for folder in [assets, frameworks, contents/'MacOS']: folder.mkdir(parents=True, exist_ok=True)
    if previous.get('dependencies') != current['dependencies']:
        copy_file(dependencies[0], frameworks/'libpdfium.dylib')
        subprocess.run(['codesign','--force','--sign','-',str(frameworks/'libpdfium.dylib')],check=True)
        pdf = assets/'PDFium'; pdf.mkdir(exist_ok=True)
        for name in ['LICENSE','VERSION','args.gn','ARCHIVE_SHA256']: copy_file(root/'vendor/pdfium'/name, pdf/name)
        for source, destination in [(root/'vendor/pdfium/licenses',pdf/'licenses'),(framework,frameworks/'Sparkle.framework')]:
            if destination.exists(): shutil.rmtree(destination)
            shutil.copytree(source,destination,symlinks=True)
        copy_file(sparkle/'LICENSE',assets/'Sparkle-LICENSE.txt')
    if previous.get('resources') != current['resources']:
        copy_file(preview/'AppIcon.icns',assets/'AppIcon.icns')
        for name in ['AppIcon.png','Rainbow.png']: copy_file(root/'assets'/name,assets/name)
        copy_file(root/'LICENSE',assets/'LudicrousPDF-LICENSE.txt')
        (contents/'Info.plist').write_bytes(plistlib.dumps(info))
    if previous.get('binary') != current['binary']: copy_file(binary,contents/'MacOS/LudicrousPDF')
    subprocess.run(['codesign','--force','--sign','-',str(target)],check=True)
    if target != app:
        app.parent.mkdir(exist_ok=True)
        if app.exists(): os.replace(app,stage/'Previous.app')
        os.replace(target,app)
    state_path.write_text(json.dumps(current)+'\n')
finally:
    shutil.rmtree(stage)
# Remove only the old local debug bundle; preserve any actual release build.
legacy = root/'dist/Ludicrous PDF.app'
try:
    old_info = plistlib.loads((legacy/'Contents/Info.plist').read_bytes())
    if old_info.get('LudicrousBuildConfiguration') == 'debug': shutil.rmtree(legacy)
except (OSError, ValueError, plistlib.InvalidFileException):
    pass
print(f'Built development app: {app}')
