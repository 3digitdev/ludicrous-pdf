#!/usr/bin/env python3
"""Profile only document selection/copy and subsequent idle/resource release."""
import argparse, json, subprocess, time
from pathlib import Path
import psutil
from profile_build import require_release_app
root = Path(__file__).resolve().parents[1]
p = argparse.ArgumentParser(); p.add_argument('pdfs', nargs='+'); p.add_argument('--label', default='editing-performance')
args = p.parse_args(); require_release_app(root)
out = root/'output/macos'; out.mkdir(parents=True, exist_ok=True)
log = out/(args.label+'.log'); command = [str(root/'dist/Ludicrous PDF.app/Contents/MacOS/LudicrousPDF')]
for path in args.pdfs: command += ['--open', str(Path(path).resolve())]
command += ['--editing-smoke', '--editing-performance', '--snapshot', str(out/(args.label+'.png'))]
samples = []; start = time.monotonic()
with log.open('w') as f:
    process = subprocess.Popen(command, cwd=root, stdout=f, stderr=subprocess.STDOUT)
    app = psutil.Process(process.pid)
    while process.poll() is None:
        try:
            cpu = app.cpu_times(); rss = app.memory_info().rss
            phases = [line.split()[1] for line in log.read_text().splitlines() if line.startswith('EDITING_PHASE ')]
            samples.append((time.monotonic()-start, cpu.user+cpu.system, rss, phases[-1] if phases else 'working'))
        except psutil.Error: pass
        if time.monotonic()-start > 45:
            process.kill(); process.wait(); raise RuntimeError(log.read_text())
        time.sleep(.025)
assert process.returncode == 0, log.read_text()
lines = log.read_text().splitlines()
report = json.loads(next(line.split(' ',1)[1] for line in lines if line.startswith('EDITING_METRICS ')))
report['peak_sampled_rss_mib'] = round(max(x[2] for x in samples)/1048576,1)
report['sampled_cpu_seconds'] = round(samples[-1][1],3)
for phase in ['idle','released']:
    values = [x for x in samples if x[-1] == phase]
    settled = [x for x in values if x[0] > values[0][0]+1]
    report[phase+'_settled_cpu_percent_one_core'] = round(100*(settled[-1][1]-settled[0][1])/(settled[-1][0]-settled[0][0]),2)
    report[phase+'_rss_mib'] = round(values[-1][2]/1048576,1)
for line in lines:
    if line.startswith('EDITING_MEMORY '):
        _, phase, footprint = line.split(); report[phase+'_physical_footprint_mib'] = round(int(footprint)/1048576,1)
(out/(args.label+'.json')).write_text(json.dumps(report,indent=2)+'\n')
print(json.dumps(report,indent=2))
