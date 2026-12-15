import subprocess,time,json,pathlib,psutil,os
server=subprocess.Popen(['tmp/bench-venv/bin/python','benchmark/server.py'],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
results=json.loads(pathlib.Path("output/pdf/electron-results.json").read_text()) if pathlib.Path("output/pdf/electron-results.json").exists() else []
try:
 time.sleep(1)
 for file in ['book','triple','sheet']:
  for scale,mode in [(1.5,'full'),(3,'random')]:
   for rep in range(1 if mode=="full" else 3):
    if any(r["path"]==file and r["mode"]==mode and r["rep"]==rep for r in results): continue
    start=time.monotonic(); p=subprocess.Popen(['node_modules/.bin/electron','benchmark/electron.cjs',file,str(scale),mode],stdout=open('tmp/electron-out.log','w'),stderr=open('tmp/electron-err.log','w')); peak=0
    while p.poll() is None:
     try:
      procs=[psutil.Process(p.pid)]+psutil.Process(p.pid).children(recursive=True)
      rss=0
      for child in procs:
       try: rss+=child.memory_info().rss
       except psutil.Error: pass
      peak=max(peak,rss)
     except psutil.Error: pass
     if time.monotonic()-start>1800: p.kill();raise RuntimeError('timeout')
     time.sleep(.05)
    lines=pathlib.Path('tmp/electron-out.log').read_text().splitlines(); found=[x[7:] for x in lines if x.startswith('RESULT ')]
    if not found: raise RuntimeError(pathlib.Path('tmp/electron-err.log').read_text())
    d=json.loads(found[-1]);d.update(rep=rep,peak_tree_rss_mib=peak/1048576,wall_s=time.monotonic()-start);results.append(d);pathlib.Path('output/pdf/electron-results.json').write_text(json.dumps(results,indent=2));print(json.dumps(d),flush=True)
finally:server.terminate()
