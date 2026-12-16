#!/usr/bin/env python3
"""Profile real Tandem layouts/search and measure idle/after-release resource use."""
import argparse, json, subprocess, time
from pathlib import Path
import psutil
from profile_build import require_release_app

ROOT = Path(__file__).resolve().parents[1]
p = argparse.ArgumentParser()
p.add_argument('first'); p.add_argument('second'); p.add_argument('--extra')
p.add_argument('--full', action='store_true'); p.add_argument('--query', default='dragon')
p.add_argument('--page-layouts', action='store_true', help='Exercise continuous facing pages in both readers')
p.add_argument('--label', default='tandem-performance'); args = p.parse_args()
require_release_app(ROOT)
out = ROOT / 'output/macos'; out.mkdir(parents=True, exist_ok=True)
log_path = out / (args.label + '.log')
command = [str(ROOT/'dist/Ludicrous PDF.app/Contents/MacOS/LudicrousPDF'), '--open', str(Path(args.first).resolve())]
if args.extra: command += ['--open', str(Path(args.extra).resolve())]
command += ['--tandem', str(Path(args.second).resolve()), '--search', args.query,
            '--tandem-smoke' if args.full else '--tandem-performance',
            '--tandem-library', str(ROOT/'tmp'/('library-'+args.label)), '--snapshot', str(out/(args.label+'.png'))]
if args.page_layouts: command += ['--tandem-page-layouts']
peak = cpu = 0; start = time.monotonic(); samples = []
with log_path.open('w') as log:
    process = subprocess.Popen(command, cwd=ROOT, stdout=log, stderr=subprocess.STDOUT)
    while process.poll() is None:
        try:
            app = psutil.Process(process.pid); rss = app.memory_info().rss
            t = app.cpu_times(); cpu = t.user + t.system
            peak = max(peak, rss)
            lines = log_path.read_text(errors='replace').splitlines()
            phases = [line.split(' ', 1)[1] for line in lines if line.startswith('TANDEM_PHASE ')]
            phase = phases[-1] if phases else 'working'
            samples.append((time.monotonic()-start, cpu, rss, phase))
        except psutil.Error: pass
        if time.monotonic()-start > 120:
            process.kill(); raise RuntimeError('Tandem run timed out:\n'+log_path.read_text())
        time.sleep(.025)
if process.returncode: raise RuntimeError(log_path.read_text())
reports = [line.split(' ',1)[1] for line in log_path.read_text().splitlines() if line.startswith('TANDEM_METRICS ')]
assert reports, log_path.read_text()
report = json.loads(reports[-1]); report['peak_rss_mib'] = round(peak/1048576,1)
for line in log_path.read_text().splitlines():
    if line.startswith('TANDEM_MEMORY '):
        _, phase, footprint = line.split()
        report[phase+'_physical_footprint_mib'] = round(int(footprint)/1048576,1)
report['sampled_cpu_seconds'] = round(cpu,3); report['wall_seconds'] = round(time.monotonic()-start,2)
for phase in ['idle','released']:
    values = [sample for sample in samples if sample[-1]==phase]
    if len(values)>2:
        elapsed = values[-1][0]-values[0][0]
        report[phase+'_mean_cpu_percent_one_core'] = round(100*(values[-1][1]-values[0][1])/max(.001,elapsed),2)
        report[phase+'_rss_mib'] = round(values[-1][2]/1048576,1)
        settled = [value for value in values if value[0] >= values[0][0] + 2]
        if len(settled) > 2:
            report[phase+'_settled_cpu_percent_one_core'] = round(100*(settled[-1][1]-settled[0][1])/max(.001,settled[-1][0]-settled[0][0]),2)
assert len(report['switch_ms'])==9
assert report['resident_bitmap_bytes']<=24_000_000*4
(out/(args.label+'.json')).write_text(json.dumps(report,indent=2)+'\n')
(out/(args.label+'.samples.json')).write_text(json.dumps(samples))
print(json.dumps(report,indent=2))
