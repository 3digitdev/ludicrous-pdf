import subprocess,time,pathlib
s=subprocess.Popen(['tmp/bench-venv/bin/python','benchmark/server.py'],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
try:
 time.sleep(1); p=subprocess.run(['node_modules/.bin/electron','benchmark/probe.cjs'],capture_output=True,text=True);pathlib.Path('output/pdf/form-log.txt').write_text(p.stdout+'\n'+p.stderr);print(p.stdout,p.stderr)
 if p.returncode or not pathlib.Path("output/pdf/form-probe.json").exists(): raise RuntimeError("Form probe failed")
finally:s.terminate()
