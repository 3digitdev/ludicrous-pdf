import json,time,pathlib
from pypdf import PdfReader,PdfWriter
root=pathlib.Path(__file__).resolve().parents[1]; files=[pathlib.Path('/Users/max/Downloads/PF 2e - Core Rulebook [4th Printing].pdf'),pathlib.Path('/Users/max/Downloads/Locke Character Sheet.pdf')]
results=[]
for path in files:
 r=PdfReader(path); scripts=[]; actions=[]
 for i in range(1,r.trailer['/Size']):
  try:
   from pypdf.generic import IndirectObject
   o=r.get_object(IndirectObject(i,0,r))
   if isinstance(o,dict) and '/JS' in o:
    v=o['/JS']; s=v.get_data().decode('utf-8','replace') if hasattr(v,'get_data') else str(v); scripts.append({'object':i,'code':s})
  except Exception: pass
 fields=r.get_fields() or {}; outline=r.outline
 def count(a): return sum(count(x) if isinstance(x,list) else 1 for x in a)
 result={'file':str(path),'bytes':path.stat().st_size,'pages':len(r.pages),'outline_entries':count(outline),'fields':len(fields),'xfa':'/XFA' in r.trailer['/Root'].get('/AcroForm',{}),'scripts':scripts,'field_sample':list(fields)[:30]}; results.append(result)
 print(json.dumps({k:v for k,v in result.items() if k!='scripts'}),flush=True)
(root/'output/pdf/inspection.json').write_text(json.dumps(results,indent=2))
r=PdfReader(files[0]); w=PdfWriter()
for _ in range(3): w.append(PdfReader(files[0]),import_outline=True)
out=root/'tmp/pdfs/rulebook-3x.pdf'; w.write(out); print('merged',len(w.pages),out.stat().st_size,flush=True)
