#!/usr/bin/env python3
"""Native layouts/gesture checks, peak RSS, CPU, and idle/release measurements."""
import argparse
import json
import subprocess
import time
from pathlib import Path
import psutil
from profile_build import require_release_app

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser()
parser.add_argument('pdf'); parser.add_argument('--label', default='page-layouts')
args = parser.parse_args()
require_release_app(root)
out = root/'output/macos'; out.mkdir(parents=True, exist_ok=True)
log = out/(args.label+'.log'); start = time.monotonic(); samples = []
with log.open('w') as handle:
    process = subprocess.Popen([str(root/'dist/Ludicrous PDF.app/Contents/MacOS/LudicrousPDF'),
        '--open', str(Path(args.pdf).resolve()), '--page-layout-smoke', '--layout-performance',
        '--snapshot', str(out/(args.label+'.png'))], stdout=handle, stderr=subprocess.STDOUT, cwd=root)
    app = psutil.Process(process.pid)
    while process.poll() is None:
        try:
            cpu = app.cpu_times(); rss = app.memory_info().rss
            phases = [line.split()[1] for line in log.read_text().splitlines() if line.startswith('LAYOUT_PHASE ')]
            samples.append([time.monotonic()-start, cpu.user+cpu.system, rss, phases[-1] if phases else 'working'])
        except psutil.Error: pass
        if time.monotonic()-start > 75:
            process.kill(); process.wait(); raise RuntimeError(log.read_text())
        time.sleep(.025)
assert process.returncode == 0, log.read_text()
reports = [line.split(' ',1)[1] for line in log.read_text().splitlines() if line.startswith('LAYOUT_METRICS ')]
assert reports, log.read_text()
report = json.loads(reports[-1]); report['peak_rss_mib'] = round(max(x[2] for x in samples)/1048576,1)
report['sampled_cpu_seconds'] = round(samples[-1][1],3); report['wall_seconds'] = round(time.monotonic()-start,2)
for phase in ['idle','released']:
    values = [x for x in samples if x[3] == phase]
    report[phase+'_rss_mib'] = round(values[-1][2]/1048576,1)
    settled = [x for x in values if x[0] >= values[0][0]+2]
    report[phase+'_settled_cpu_percent_one_core'] = round(100*(settled[-1][1]-settled[0][1])/(settled[-1][0]-settled[0][0]),2)
for line in log.read_text().splitlines():
    if line.startswith('LAYOUT_MEMORY '):
        _, phase, memory = line.split(); report[phase+'_physical_footprint_mib'] = round(int(memory)/1048576,1)
assert report['resident_pages'] <= 12 and report['resident_bitmap_bytes'] <= 96_000_000
(out/(args.label+'.json')).write_text(json.dumps(report,indent=2)+'\n')
(out/(args.label+'.samples.json')).write_text(json.dumps(samples))
print(json.dumps(report,indent=2))
