"""Prepare a Windows update with the publisher's existing Mac Keychain identity."""
import base64
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile

from package import root, setup, version, sha

descriptor = f'LudicrousPDF-{version}-Windows.update'
account = 'ludicrous-pdf-updates'
tools = root/'tmp/swift-build/artifacts/sparkle/Sparkle/bin'


def payload(installer, notes, release=version):
    """Bind the exact installer, product, platform, version and displayed notes."""
    size = installer.stat().st_size
    if not 0 < size <= 128 * 1024 * 1024:
        raise ValueError('Unexpected installer size')
    if len(notes.encode('utf-16-le')) > 16384 or '\0' in notes:
        raise ValueError('Windows release notes exceed 8192 UTF-16 units or contain NUL')
    body = dict(format='dev.3digit.ludicrouspdf.windows-x64.v1', version=release,
                file=f'LudicrousPDF-{release}-Setup.exe', size=size,
                sha256=sha(installer), notes=notes)
    data = json.dumps(body, ensure_ascii=False, separators=(',', ':')).encode('utf-8')
    if len(data) + 129 > 65536:
        raise ValueError('Windows update metadata exceeds 64 KiB')
    return data


def prepare(dist, sign=False):
    path = dist/descriptor
    data = payload(dist/setup, (root/'RELEASE-NOTES.md').read_text(encoding='utf-8').strip())
    if not sign and not path.exists():
        raise SystemExit('On the release Mac run python3 windows/publish.py --sign first.')
    expected = plistlib.loads((root/'macos/Info.plist').read_bytes())['SUPublicEDKey']
    key = subprocess.check_output([tools/'generate_keys', '--account', account, '-p'],
                                  text=True).strip()
    if key != expected:
        raise SystemExit('Wrong Windows update signing identity')
    command = [tools/'sign_update', '--account', account]
    with tempfile.TemporaryDirectory() as directory:
        message = Path(directory)/'windows-update.bin'
        message.write_bytes(data)
        if sign:
            sig = base64.b64decode(subprocess.check_output([*command, '-p', message]).strip(),
                                   validate=True)
        else:
            first, signed = path.read_bytes().split(b'\n', 1)
            if data != signed:
                raise SystemExit('Installer or release notes changed after signing')
            sig = bytes.fromhex(first.decode('ascii'))
        if len(sig) != 64:
            raise SystemExit('Invalid Ed25519 signature length')
        subprocess.run([*command, '--verify', message, base64.b64encode(sig).decode('ascii')],
                       check=True)
        verified = sig.hex().encode('ascii') + b'\n' + data
        if sign:
            path.write_bytes(verified)
        elif verified != path.read_bytes():
            raise SystemExit('Invalid Windows update descriptor')
    print('Verified signed Windows update', descriptor)
