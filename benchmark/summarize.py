import json,statistics,pathlib
root=pathlib.Path('output/pdf')
for filename in ['electron-results.json','native-results.json','chrome-results.json']:
 if not (root/filename).exists():continue
 data=json.loads((root/filename).read_text());groups={}
 for d in data:groups.setdefault((d['path'],d['scale'],d['mode']),[]).append(d)
 print(filename)
 for k,rows in groups.items():
  metrics=['open_ms','first_ms','median_ms','p95_ms','total_render_s','peak_tree_rss_mib','peak_rss_mib','outline_ms','max_event_loop_lag_ms']
  print(k,len(rows),{m:round(statistics.median([r[m] for r in rows]),2) for m in metrics if m in rows[0]})
