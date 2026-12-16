"""Package only a fresh CMake install tree. Requires the Release build and Inno Setup 7."""
import argparse
import hashlib
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import zipfile

root = Path(__file__).resolve().parents[1]
version = re.search(r'project\(LudicrousPDF VERSION ([\d.]+)', (root/'windows/CMakeLists.txt').read_text())[1]
prefix = f'LudicrousPDF-{version}'
setup = f'{prefix}-Setup.exe'
portable = f'{prefix}-Windows-x64.zip'
sums = f'{prefix}-Windows-SHA256SUMS.txt'
binary_files = ['LudicrousPDF.exe', 'brick_core.dll', 'pdfium.dll']


def sha(path):
    with path.open('rb') as f:
        digest = hashlib.sha256()
        for chunk in iter(lambda: f.read(1024 * 1024), b''):
            digest.update(chunk)
        return digest.hexdigest()


def compiler():
    local = root / 'tmp/inno/ISCC.exe'
    return str(local) if local.exists() else shutil.which('ISCC') or 'ISCC.exe'


def compile_setup(stage, output, *options):
    subprocess.run([compiler(), '-q', '-ni', f'-dVersion={version}', f'-dStage={stage}',
                    f'-o{output}', *options, root/'windows/setup.iss'], check=True)


def package(output):
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=root/'tmp') as directory:
        work = Path(directory)
        stage = work/'Ludicrous PDF'
        subprocess.run(['cmake', '--install', root/'tmp/windows', '--config', 'Release',
                        '--prefix', stage], check=True)
        files = sorted(p for p in stage.rglob('*') if p.is_file())
        allowed = {*binary_files, 'wayfarer-character-sheet.pdf', 'LICENSE.txt', 'PDFium-LICENSE.txt'}
        if {p.name for p in files if p.parent == stage} != allowed or not (stage/'licenses').is_dir():
            raise RuntimeError('Unexpected application payload')
        for p in files:
            if p.parent != stage and (p.parent != stage/'licenses' or p.suffix not in {'.txt', '.md', '.ijg'}):
                raise RuntimeError(f'Unexpected bundled file {p.name}')
        for binary in binary_files:
            if any(name in (stage/binary).read_bytes().lower() for name in
                   (b'vcruntime140.dll', b'vcruntime140_1.dll', b'msvcp140.dll')):
                raise RuntimeError(f'{binary} needs an external Visual C++ runtime')
        compile_setup(stage, work)
        with zipfile.ZipFile(work/portable, 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
            for p in files:
                archive.write(p, p.relative_to(work).as_posix())
        with zipfile.ZipFile(work/portable) as archive:
            for p in files:
                if archive.read(p.relative_to(work).as_posix()) != p.read_bytes():
                    raise RuntimeError(f'ZIP verification failed for {p.name}')
        (work/sums).write_text(''.join(f'{sha(work/name)}  {name}\n' for name in [setup, portable]),
                               encoding='ascii', newline='\n')
        for name in [setup, portable, sums]:
            shutil.copyfile(work/name, output/name)
            if sha(work/name) != sha(output/name):
                raise RuntimeError('Copy verification failed')
            print(name, (output/name).stat().st_size, sha(output/name))


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--output', type=Path, default=root/'dist/windows')
    package(parser.parse_args().output.resolve())
