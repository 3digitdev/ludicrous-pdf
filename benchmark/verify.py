from pypdf import PdfReader
from pathlib import Path
import pypdfium2 as pdfium,json,hashlib
root=Path(__file__).resolve().parents[1]; path=root/'output/pdf/character-sheet-filled.pdf'
if path.exists():
 r=PdfReader(path); f=r.get_fields(); assert f['Genere']['/V']=='Benchmark Test'; assert len(f)==245
 d=pdfium.PdfDocument(path); d.init_forms()
 for i in range(len(d)):
  p=d[i];b=p.render(scale=1.5);b.to_pil().save(str(root/f'output/pdf/filled-sheet-page-{i+1}.png'));b.close();p.close()
 print('PASS: 245 fields preserved; Genere canonical value matches; rendered all 3 pages')
paths=[Path('/Users/max/Downloads/PF 2e - Core Rulebook [4th Printing].pdf'),Path('/Users/max/Downloads/Locke Character Sheet.pdf'),root/'tmp/pdfs/rulebook-3x.pdf']
checks=[]
for p in paths:
 r=PdfReader(p)
 checks.append({'path':str(p),'pages':len(r.pages),'bytes':p.stat().st_size,'sha256':hashlib.file_digest(p.open('rb'),'sha256').hexdigest()})
(root/'output/pdf/files.json').write_text(json.dumps(checks,indent=2));print(json.dumps(checks,indent=2))
