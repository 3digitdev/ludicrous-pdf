import sys,time,json,resource,random,gc
import pypdfium2 as pdfium
path=sys.argv[1]; scale=float(sys.argv[2]); mode=sys.argv[3]
t=time.perf_counter(); doc=pdfium.PdfDocument(path); doc.init_forms(); opened=time.perf_counter()-t
indices=list(range(len(doc))) if mode=='full' else [((i*1664525+1013904223)&0xffffffff)%len(doc) for i in range(100)]
times=[]; peak=0
for j,i in enumerate(indices):
 t=time.perf_counter(); page=doc[i]; bitmap=page.render(scale=scale); times.append((time.perf_counter()-t)*1000)
 if j==0: bitmap.to_pil().save('output/pdf/native-'+('sheet' if len(doc)==3 else 'book')+'.png')
 bitmap.close(); page.close()
 if j%100==0: print(json.dumps({'progress':j,'total':len(indices)}),flush=True)
s=sorted(times)
print(json.dumps({'engine':'PDFium','path':path,'scale':scale,'mode':mode,'pages':len(doc),'open_ms':opened*1000,'first_ms':times[0],'median_ms':s[len(s)//2],'p95_ms':s[int(len(s)*.95)],'total_render_s':sum(times)/1000,'peak_rss_mib':resource.getrusage(resource.RUSAGE_SELF).ru_maxrss/1048576,'renders':len(times),'pdfium':str(pdfium.PDFIUM_INFO),'binding':str(pdfium.PYPDFIUM_INFO)}),flush=True)
