"""Independently inspect the native smoke test's portable PDF export."""
import json
import sys
from pathlib import Path
from pypdf import PdfReader

package = Path(sys.argv[1]).resolve()
manifest = json.loads((package / 'manifest.tandem').read_text())
assert len(manifest['documents']) == 2
assert len(manifest['marks']) == 2
assert any(mark.get('target') for mark in manifest['marks'])
assert any(mark['pdfAnnotation'] for mark in manifest['marks'])
documents = [PdfReader(package / entry['path']) for entry in manifest['documents']]
assert documents[0].get_fields()['Name']['/V'] == 'Tandem Form Test'
annotations = [ref.get_object() for page in documents[0].pages for ref in page.get('/Annots', [])]
assert any(item.get('/Subtype') == '/Highlight'
           and item.get('/Contents') == 'Tandem annotation test' for item in annotations)
source = Path(__file__).resolve().parents[1] / 'tmp' / 'Tandem A.pdf'
assert PdfReader(source).get_fields()['Name']['/V'] == 'Ada'
print('PASS portable export contains ordinary PDFs with edited form values, PDF notes, and passage links; source PDF unchanged')
