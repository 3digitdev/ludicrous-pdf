#!/usr/bin/env python3
"""Profile real native tab switches/search while sampling the app's own RSS."""
import argparse,json,subprocess,time
from pathlib import Path
import psutil
from profile_build import require_release_app

ROOT=Path(__file__).resolve().parents[1]
p=argparse.ArgumentParser();p.add_argument('files',nargs='+');p.add_argument('--query',default='dragon');p.add_argument('--search-tab',type=int,default=0);p.add_argument('--label',default='tabs-performance');args=p.parse_args()
require_release_app(ROOT)
out=ROOT/'output/macos';out.mkdir(parents=True,exist_ok=True)
command=[str(ROOT/'dist/Ludicrous PDF.app/Contents/MacOS/LudicrousPDF')]
for path in args.files:command+=['--open',str(Path(path).resolve())]
command+=['--tab-smoke','--select-tab',str(args.search_tab),'--search',args.query,'--snapshot',str(out/(args.label+'.png'))]
start=time.monotonic();peak=0;sampled_cpu=0;sampled_elapsed=0
with (out/(args.label+'.log')).open('w') as log:
 process=subprocess.Popen(command,stdout=log,stderr=subprocess.STDOUT,cwd=ROOT)
 while process.poll() is None:
  try:
   app=psutil.Process(process.pid)
   peak=max(peak,app.memory_info().rss)
   cpu=app.cpu_times();sampled_cpu=cpu.user+cpu.system
   sampled_elapsed=time.monotonic()-start
  except psutil.Error:pass
  if time.monotonic()-start>120:
   process.kill();raise RuntimeError('Native tab/search smoke run exceeded 120 seconds')
  time.sleep(.025)
if process.returncode:raise RuntimeError((out/(args.label+'.log')).read_text())
lines=(out/(args.label+'.log')).read_text().splitlines()
reports=[line.split(' ',1)[1] for line in lines if line.startswith('WORKSPACE_METRICS ')]
assert reports,'No native workspace metrics returned'
report=json.loads(reports[-1]);report['peak_rss_mib']=round(peak/1048576,1);report['wall_seconds']=round(time.monotonic()-start,2)
report['sampled_cpu_seconds']=round(sampled_cpu,3)
report['sampled_mean_cpu_percent_one_core']=round(100*sampled_cpu/max(sampled_elapsed,.001),1)
assert len(report['pages'])==len(args.files) and all(n>0 for n in report['pages'])
assert len(report['tab_switch_ms'])>=9
assert report['tab_count']==len(args.files)
(out/(args.label+'.json')).write_text(json.dumps(report,indent=2)+'\n')
print(json.dumps(report,indent=2))
