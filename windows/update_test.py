"""Run offline checks. --install also exercises Setup with no registry or user shortcuts."""
import base64
import re
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

from package import root, compile_setup, setup
from update_sign import payload


def main():
    test = Path(sys.argv[1]).resolve()
    install = sys.argv[2:] == ['--install']
    with tempfile.TemporaryDirectory(dir=root/'tmp', prefix='Update ') as tmp:
        tmp = Path(tmp)
        (tmp/'update-test-only').touch()
        # Check the compiled release key against real data signed by Sparkle.
        # Source checkouts on Windows may have normalized the file to CRLF.
        feed = (root/'updates/appcast.xml').read_bytes().replace(b'\r\n', b'\n')
        message, trailer = feed.rsplit(b'<!-- sparkle-signatures:', 1)
        signature = re.search(rb'edSignature: (\S+)', trailer)[1]
        assert int(re.search(rb'length: (\d+)', trailer)[1]) == len(message)
        (tmp/'signed-feed.bin').write_bytes(base64.b64decode(signature, validate=True) + message)
        exe = tmp/'fixture.exe'
        if install:
            stage = tmp/'stage'
            dest = tmp/'test installation'
            stage.mkdir()
            profile = tmp/'profile'
            profile.mkdir()
            (profile/'preferences.txt').write_text('1 13 0 0 1 0 "System"\n')
            shutil.copyfile(root/'samples/wayfarer-character-sheet.pdf', tmp/'sample.pdf')
            shutil.copyfile(test, stage/'LudicrousPDF.exe')
            for name in ('brick_core.dll', 'pdfium.dll'):
                shutil.copyfile(test.parent/name, stage/name)
            (stage/'revision.txt').write_text('new')
            compile_setup(stage, tmp, '-dTestId=LudicrousPDF.OfflineUpdateTest',
                          '-dFilesOnly', '-dTestDestination='+str(dest))
            (tmp/setup).rename(exe)
            subprocess.run([exe, '/SP-', '/VERYSILENT', '/NORESTART', '/SUPPRESSMSGBOXES'],
                           check=True, timeout=90)
            assert (dest/'revision.txt').read_text() == 'new'
            (dest/'revision.txt').write_text('old')
            (dest/'keep.pdf').write_bytes(b'untouched')
            test = dest/'LudicrousPDF.exe'
        else:
            exe.write_bytes(b'non-executable fixture for offline checks')
        (tmp/'payload.bin').write_bytes(payload(exe, 'Test \u96ea\nSecond line', '0.10.0'))
        subprocess.run([test, '--install' if install else '--offline', tmp],
                       check=True, timeout=45)
        if install:
            for _ in range(450):
                if (tmp/'restored.txt').exists():
                    break
                time.sleep(.2)
            assert (tmp/'restored.txt').read_text() == 'page 2'
            assert (dest/'revision.txt').read_text() == 'new'
            assert (dest/'keep.pdf').read_bytes() == b'untouched'
            print('PASS per-user upgrade, restart, restoration of page 2 and unrelated files')
            # Wait for the relaunched test reader and Inno bootstrapper to exit.
            for _ in range(100):
                try:
                    test.rename(dest/'exited.exe')
                    break
                except PermissionError:
                    time.sleep(.1)
            time.sleep(.5)


if __name__ == '__main__':
    main()
