import subprocess,json,pathlib
files=['/Users/max/Downloads/PF 2e - Core Rulebook [4th Printing].pdf','tmp/pdfs/rulebook-3x.pdf','/Users/max/Downloads/Locke Character Sheet.pdf']; results=[]
for file in files:
 for scale,mode in [(1.5,'full'),(3,'random')]:
  for rep in range(1 if mode=="full" else 3):
   p=subprocess.Popen(['tmp/bench-venv/bin/python','benchmark/native.py',file,str(scale),mode],stdout=subprocess.PIPE,text=True)
   for line in p.stdout:
    d=json.loads(line)
    if 'engine' in d: d['rep']=rep; results.append(d); pathlib.Path('output/pdf/native-results.json').write_text(json.dumps(results,indent=2)); print(json.dumps(d),flush=True)
   if p.wait(): raise RuntimeError('native failed')
