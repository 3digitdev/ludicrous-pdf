#!/bin/bash
# Build, package, and sign update assets locally. Publishing is separate.
set -euo pipefail
cd "$(dirname "$0")"
if [ "$#" -gt 0 ]; then
  python3 - "$1" <<'PY'
import plistlib, re, sys
from pathlib import Path
version=sys.argv[1]
if not re.fullmatch(r'\d+\.\d+\.\d+', version): raise SystemExit('Use a version such as 0.1.1')
p=Path('macos/Info.plist'); info=plistlib.loads(p.read_bytes())
if tuple(map(int,version.split('.'))) < tuple(map(int,info['CFBundleShortVersionString'].split('.'))):
    raise SystemExit('Release versions must not go backwards')
if info['CFBundleShortVersionString'] != version:
    info['CFBundleShortVersionString']=version
    info['CFBundleVersion']=str(int(info['CFBundleVersion'])+1)
    p.write_bytes(plistlib.dumps(info))
PY
fi
./verify.sh
LUDICROUS_ARCHS="arm64 x86_64" ./scripts/build-macos.sh --release
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' macos/Info.plist)
release_dir="$PWD/dist/releases/$version"
mkdir -p "$release_dir"
stage=$(mktemp -d "$PWD/tmp/app-staging.noindex/release.XXXXXX")
trap 'rm -rf "$stage"' EXIT
ditto 'dist/Ludicrous PDF.app' "$stage/Ludicrous PDF.app"
ln -s /Applications "$stage/Applications"
cp INSTALL.md "$stage/INSTALL.md"
codesign --verify --deep --strict "$stage/Ludicrous PDF.app"
ditto -c -k --sequesterRsrc --keepParent "$stage/Ludicrous PDF.app" "$release_dir/Ludicrous.PDF.zip"
hdiutil create -volname 'Ludicrous PDF' -srcfolder "$stage" -format UDZO -ov "$release_dir/Ludicrous-PDF-$version-macOS-universal.dmg"
cp INSTALL.md "$release_dir/INSTALL.md"
if [ -f RELEASE-NOTES.md ]; then cp RELEASE-NOTES.md "$release_dir/RELEASE-NOTES.md"; fi
python3 scripts/updates/make-feed.py "$release_dir"
python3 scripts/updates/check-feed.py "$release_dir"
(cd "$release_dir" && shasum -a 256 *.dmg *.zip appcast.xml INSTALL.md > SHA256SUMS.txt)
echo "Release files: $release_dir"
