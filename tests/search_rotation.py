import ctypes as C
import os
from pathlib import Path
from reportlab.pdfgen import canvas

ROOT=Path(__file__).resolve().parents[1]
path=ROOT/'tmp/search-fixture.pdf'
c=canvas.Canvas(str(path),pagesize=(612,792),invariant=1)
c.setFont('Helvetica',18);c.drawString(72,720,'Dragon dragon DRAGON')
c.drawString(72,680,'The dragon guards the bridge.')
c.acroForm.textfield(name='Name',x=72,y=600,width=180,height=24,value='Arden')
c.showPage();c.setFont('Helvetica',18);c.drawString(72,720,'Another dragon. Dragon returns.');c.showPage();c.save()
lib=C.CDLL(os.environ.get("BRICK_TEST_LIBRARY", str(ROOT/'tmp/libbrick-search-tests.dylib')))
class Host(C.Structure):_fields_=[('context',C.c_void_p),('navigate',C.c_void_p),('uri',C.c_void_p),('alert',C.c_void_p)]
class Rect(C.Structure):_fields_=[('x',C.c_double),('y',C.c_double),('width',C.c_double),('height',C.c_double)]
class Hit(C.Structure):_fields_=[('start',C.c_int),('length',C.c_int),('rect',Rect),('context',C.c_uint16*384),('context_length',C.c_int),('match_offset',C.c_int),('match_length',C.c_int)]
class Size(C.Structure):_fields_=[('width',C.c_double),('height',C.c_double)]
class Point(C.Structure):_fields_=[('x',C.c_double),('y',C.c_double)]
class Buffer(C.Structure):_fields_=[('data',C.c_void_p),('length',C.c_size_t),('width',C.c_int),('height',C.c_int),('stride',C.c_int)]
def bind(name,result,*args):
 f=getattr(lib,name);f.restype=result;f.argtypes=list(args);return f
open_pdf=bind('brick_open',C.c_void_p,C.c_char_p,C.c_char_p,Host)
close=bind('brick_close',None,C.c_void_p)
select=bind('brick_select_page',C.c_int,C.c_void_p,C.c_int)
find=bind('brick_search_page',Buffer,C.c_void_p,C.c_int,C.POINTER(C.c_uint16),C.c_int,C.c_int)
free=bind('brick_free_buffer',None,Buffer)
rotate=bind('brick_set_rotation',None,C.c_void_p,C.c_int)
size=bind('brick_page_size',Size,C.c_void_p,C.c_int)
viewrect=bind('brick_view_rect',Rect,C.c_void_p,Rect)
point=bind('brick_page_point',Point,C.c_void_p,C.c_double,C.c_double)
field=bind('brick_field_type',C.c_int,C.c_void_p,C.c_double,C.c_double)
suspend=bind('brick_suspend',None,C.c_void_p)
render=bind('brick_render',Buffer,C.c_void_p,C.c_int,C.c_int)
def search(doc,page,query,case=False,limit=5000):
 raw=query.encode('utf-16-le')+b'\0\0';q=(C.c_uint16*(len(raw)//2)).from_buffer_copy(raw)
 result=find(doc,page,q,case,limit)
 try:
  if not result.data:return []
  n=result.length//C.sizeof(Hit);data=C.string_at(result.data,result.length)
  return [Hit.from_buffer_copy(data[i*C.sizeof(Hit):(i+1)*C.sizeof(Hit)]) for i in range(n)]
 finally:free(result)
a=open_pdf(str(path).encode(),None,Host());b=open_pdf(str(path).encode(),None,Host());assert a and b
try:
 assert len(search(a,0,'dragon'))==4 and len(search(a,1,'dragon'))==2
 assert len(search(a,0,'Dragon',True))==1 and len(search(a,1,'Dragon',True))==1
 assert len(search(a,0,'dragon',True))==2
 print('PASS case-insensitive and exact-case search across pages')
 for hit in search(a,0,'dragon') + search(a,1,'dragon'):
  raw=bytes(hit.context)[:hit.context_length*2]
  snippet=raw.decode('utf-16-le')
  match=raw[hit.match_offset*2:(hit.match_offset+hit.match_length)*2].decode('utf-16-le')
  assert match.lower()=='dragon' and len(snippet)>len(match)
  assert 0<hit.context_length<384
 assert 'guards the bridge' in bytes(search(a,0,'dragon')[-1].context).decode('utf-16-le')
 print('PASS bounded context snippets and exact highlight ranges')
 assert len(search(a,0,'dragon',limit=2))==2
 assert search(a,0,'unfindable')==[] and search(a,0,'')==[]
 print('PASS result limits and empty/no-match queries')
 assert select(a,0)
 hit=search(a,0,'Dragon',True)[0]
 for turn in range(4):
  rotate(a,turn);s=size(a,0)
  assert (s.width,s.height)==((792,612) if turn%2 else (612,792))
  r=viewrect(a,hit.rect)
  assert 0<=r.x<r.x+r.width<=1 and 0<=r.y<r.y+r.height<=1
  p=point(a,r.x+r.width/2,r.y+r.height/2)
  assert abs(p.x-(hit.rect.x+hit.rect.width/2))<0.1
  assert abs(p.y-(hit.rect.y+hit.rect.height/2))<0.1
  r=viewrect(a,Rect(72,600,180,24));p=point(a,r.x+r.width/2,r.y+r.height/2)
  assert field(a,p.x,p.y)==6
  image=render(a,600,800);assert image.length>0;free(image)
 print('PASS all four rotations, search highlight geometry, and form hit-testing')
 assert size(b,0).width==612
 rotate(b,2);assert size(a,0).width==792
 suspend(a);assert select(a,1);assert len(search(b,0,'dragon'))==4
 assert select(a,0)
 print('PASS independent documents and suspend/resume')
finally:close(a);close(b)
print('All search and rotation checks passed.')
