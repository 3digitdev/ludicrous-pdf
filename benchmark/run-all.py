import subprocess,time
for script,log in [('benchmark/run-electron.py','output/pdf/electron-progress.log'),('benchmark/run-native.py','output/pdf/native-progress.log')]:
 with open(log,'w') as f:
  r=subprocess.run(['tmp/bench-venv/bin/python',script],stdout=f,stderr=subprocess.STDOUT)
 if r.returncode: raise RuntimeError(script+' failed')
 print(script+' complete',flush=True)
 time.sleep(3)
for script in ['benchmark/run-chrome.py','benchmark/functional.py']:
 r=subprocess.run(['tmp/bench-venv/bin/python',script])
 if r.returncode:raise RuntimeError(script+' failed')
 print(script+' complete',flush=True)
