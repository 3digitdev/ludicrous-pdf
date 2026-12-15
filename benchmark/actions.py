from pypdf import PdfReader
from pypdf.generic import IndirectObject
import json,logging
logging.getLogger('pypdf').setLevel(logging.ERROR)
r=PdfReader('/Users/max/Downloads/Locke Character Sheet.pdf'); out=[]
for gen,items in r.xref.items():
 for i in items:
  try:
   o=r.get_object(IndirectObject(i,gen,r))
   if isinstance(o,dict):
    if any(k in o for k in ['/JS','/AA','/A']):
     out.append({'id':f'{i} {gen}','object':str(o)})
  except: pass
print(json.dumps(out,indent=2))
