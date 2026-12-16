"""Test the installer with a disposable identity, shortcut locations and HKCU subtree."""
from pathlib import Path
import argparse
import subprocess
import tempfile
import time
import uuid
import winreg
import zipfile
from package import compile_setup, root, setup, portable, sha, sums


def value(key, name):
    try:
        with winreg.OpenKey(winreg.HKEY_CURRENT_USER, key, 0,
                            winreg.KEY_READ | winreg.KEY_WOW64_64KEY) as k:
            return winreg.QueryValueEx(k, name)[0]
    except FileNotFoundError:
        return None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--files-only', action='store_true', help='Skip registry writes in restricted environments')
    parser.add_argument('--dist', type=Path, default=root/'dist/windows')
    args = parser.parse_args()
    files_only, dist = args.files_only, args.dist.resolve()
    for line in (dist/sums).read_text().splitlines():
        expected, path = line.split('  ')
        assert sha(dist/path) == expected
    identity = 'LudicrousPDF.Test.' + uuid.uuid4().hex
    uninstall = rf'Software\Microsoft\Windows\CurrentVersion\Uninstall\{identity}_is1'
    keys = rf'Software\{identity}'
    prog = keys + r'\Classes\LudicrousPDF.Document\shell\open\command'
    handler = keys + r'\Classes\.pdf\OpenWithProgids'
    apps = keys + r'\RegisteredApplications'
    assert value(uninstall, 'UninstallString') is None
    with tempfile.TemporaryDirectory(dir=root/'tmp', prefix='Setup ') as temp:
        folder = Path(temp)
        stage = folder/'Ludicrous PDF'
        dest = folder/'Installed \u96ea'
        with zipfile.ZipFile(dist/portable) as z:
            z.extractall(folder)
        compile_setup(stage, folder, '-dTestId='+identity, *(['-dFilesOnly'] if files_only else []))
        exe = folder/setup
        remove = dest/'unins000.exe'

        def run(program, *args, expect_failure=False):
            log = folder/'test.log'
            result = subprocess.run([program, '/VERYSILENT', '/NORESTART', '/SUPPRESSMSGBOXES',
                                     '/SP-', '/LOG='+str(log), *args], timeout=90)
            if bool(result.returncode) != expect_failure:
                lines = log.read_text(encoding='utf-8-sig', errors='replace').splitlines()
                print(ascii('\n'.join(line for line in lines if any(t in line.lower() for t in
                      ('error', 'denied', 'failed', 'exception', 'unable', 'cannot', 'registry', 'shortcut')))[-1800:]))
                raise RuntimeError(f'{program.name} returned {result.returncode}')

        def install(*tasks):
            run(exe, '/DIR='+str(dest), *tasks)
            for path in stage.rglob('*'):
                if path.is_file():
                    assert sha(path) == sha(dest/path.relative_to(stage))
            assert remove.exists()
            if not files_only:
                assert str(remove) in value(uninstall, 'UninstallString')
            assert (dest/'TestStart/Ludicrous PDF.lnk').exists()

        def uninstall_app():
            run(remove)
            for _ in range(100):
                if not remove.exists():
                    break
                time.sleep(.1)
            assert value(uninstall, 'UninstallString') is None
            assert value(prog, '') is None and value(handler, 'LudicrousPDF.Document') is None
            assert value(apps, 'Ludicrous PDF') is None
            assert not any(dest.rglob('*.lnk')) and not any(dest.rglob('*.exe'))
            assert not any(dest.rglob('*.dll'))

        try:
            install('/TASKS=desktopicon,pdf')
            if not files_only:
                assert value(prog, '') == f'"{dest / "LudicrousPDF.exe"}" "%1"'
                assert value(handler, 'LudicrousPDF.Document') == ''
                assert value(apps, 'Ludicrous PDF') == keys + r'\LudicrousPDF\Capabilities'
            assert (dest/'TestDesktop/Ludicrous PDF.lnk').exists()
            if not files_only:
                print('PASS PDF registration and uninstall entry')
            print('PASS files and shortcuts')
            personal = dest/'keep-me.pdf'
            personal.write_bytes(b'private test data')
            (dest/'brick_core.dll').write_bytes(b'test replacement')
            install()
            assert personal.read_bytes() == b'private test data'
            print('PASS in-place repair and unrelated file preservation')
            uninstall_app()
            assert personal.read_bytes() == b'private test data'
            run(exe, '/DIR='+str(dest), expect_failure=True)
            assert personal.read_bytes() == b'private test data' and not remove.exists()
            print('PASS uninstall and refusal to overwrite an unowned folder')
            dest = folder/'Opt out'
            remove = dest/'unins000.exe'
            install('/TASKS=')
            assert value(prog, '') is None
            assert not (dest/'TestDesktop/Ludicrous PDF.lnk').exists()
            uninstall_app()
            print('PASS opt-out installation and removal')
        finally:
            if remove.exists() and (files_only or value(uninstall, 'UninstallString')):
                run(remove)
            # Only remove empty keys from this run's unique namespace.
            for suffix in [r'\Classes\.pdf', r'\Classes', r'\RegisteredApplications',
                           r'\LudicrousPDF', '']:
                if files_only:
                    break
                try:
                    winreg.DeleteKeyEx(winreg.HKEY_CURRENT_USER, keys + suffix)
                except FileNotFoundError:
                    pass


if __name__ == '__main__':
    main()
