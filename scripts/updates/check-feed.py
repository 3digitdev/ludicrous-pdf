#!/usr/bin/env python3
"""Check signed local update assets, including rejection of deliberate corruption."""
import argparse
import subprocess
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path

parser = argparse.ArgumentParser()
parser.add_argument('release_dir', type=Path)
args = parser.parse_args()
release = args.release_dir.resolve()
root = Path(__file__).resolve().parents[2]
tool = root / 'tmp/swift-build/artifacts/sparkle/Sparkle/bin/sign_update'
base = [str(tool), '--account', 'ludicrous-pdf-updates', '--verify']
feed = release / 'appcast.xml'
enclosure = ET.parse(feed).find('./channel/item/enclosure')
if enclosure is None:
    raise SystemExit('No update enclosure in appcast')
signature = enclosure.attrib['{http://www.andymatuschak.org/xml-namespaces/sparkle}edSignature']
archive = release / 'Ludicrous.PDF.zip'
if int(enclosure.attrib['length']) != archive.stat().st_size:
    raise SystemExit('Archive length differs from signed feed')
subprocess.run(base + [str(feed)], check=True)
subprocess.run(base + [str(archive), signature], check=True)
with tempfile.TemporaryDirectory(prefix='ludicrous-pdf-signature-check-') as temporary:
    bad_archive = Path(temporary) / 'bad.zip'
    bad_archive.write_bytes(archive.read_bytes() + b'corruption')
    bad_feed = Path(temporary) / 'bad.xml'
    bad_feed.write_bytes(feed.read_bytes().replace(b'Ludicrous.PDF.zip', b'XX.Viewer.zip'))
    for command in [base + [str(bad_archive), signature], base + [str(bad_feed)]]:
        result = subprocess.run(command, capture_output=True)
        if result.returncode == 0:
            raise SystemExit('Signature verification unexpectedly accepted corrupted data')
print('Verified feed and archive; corrupted feed and archive correctly rejected.')
