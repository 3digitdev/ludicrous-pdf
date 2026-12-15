import subprocess,time,json,pathlib,psutil
server=subprocess.Popen(['tmp/bench-venv/bin/python','benchmark/server.py'],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
try:
 time.sleep(1)
 p=subprocess.run(['node','benchmark/chrome.cjs'],capture_output=True,text=True)
 pathlib.Path('output/pdf/chrome-log.txt').write_text(p.stdout+'\n'+p.stderr)
 if p.returncode:raise RuntimeError(p.stderr)
finally:server.terminate()
