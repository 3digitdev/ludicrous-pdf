"""Focused PDFium clipboard-state and persistent highlight operations."""
import ctypes as C
import os
from pathlib import Path
from reportlab.pdfgen import canvas
from pypdf import PdfReader

root = Path(__file__).resolve().parents[1]
fixture = root/'tmp/editing.pdf'
c = canvas.Canvas(str(fixture), pagesize=(612,792), invariant=1)
c.setFont('Helvetica',18); c.drawString(52,675,'A dragon guards the northern bridge.')
c.acroForm.textfield(name='Name', x=52,y=535,width=240,height=26,value='Ada')
c.acroForm.textfield(name='ReadOnly', x=52,y=450,width=240,height=26,value='Fixed',fieldFlags='readOnly')
c.acroForm.textfield(name='Secret', x=52,y=365,width=240,height=26,value='',fieldFlags='password')
c.showPage(); c.drawString(52,675,'Another page.'); c.showPage(); c.save()
lib=C.CDLL(os.environ.get("BRICK_TEST_LIBRARY", str(root/'tmp/libbrick-editing-tests.dylib')))
class Host(C.Structure): _fields_=[('context',C.c_void_p),('navigate',C.c_void_p),('uri',C.c_void_p),('alert',C.c_void_p)]
class Rect(C.Structure): _fields_=[('x',C.c_double),('y',C.c_double),('width',C.c_double),('height',C.c_double)]
class State(C.Structure): _fields_=[('flags',C.c_int),('focus',Rect)]
class Buffer(C.Structure): _fields_=[('data',C.c_void_p),('length',C.c_size_t),('width',C.c_int),('height',C.c_int),('stride',C.c_int)]
class Region(C.Structure): _fields_=[('index',C.c_int),('editable',C.c_int),('has_note',C.c_int),('identifier',C.c_char*128),('rect',Rect)]
def bind(name,result,*args):
 f=getattr(lib,name); f.restype=result; f.argtypes=list(args); return f
open_pdf=bind('brick_open',C.c_void_p,C.c_char_p,C.c_char_p,Host)
close=bind('brick_close',None,C.c_void_p); select=bind('brick_select_page',C.c_int,C.c_void_p,C.c_int)
state=bind('brick_edit_state',State,C.c_void_p); focus=bind('brick_focus_field',C.c_int,C.c_void_p,C.c_char_p)
all_text=bind('brick_select_all',C.c_int,C.c_void_p); selected=bind('brick_selected_text',Buffer,C.c_void_p)
replace=bind('brick_replace_selection',None,C.c_void_p,C.POINTER(C.c_uint16))
value=bind('brick_field_value',Buffer,C.c_void_p,C.c_char_p); free=bind('brick_free_buffer',None,Buffer)
undo=bind('brick_undo',C.c_int,C.c_void_p); redo=bind('brick_redo',C.c_int,C.c_void_p)
add=bind('brick_add_highlight_on_page',C.c_int,C.c_void_p,C.c_int,C.POINTER(Rect),C.c_int,C.POINTER(C.c_uint16),C.POINTER(C.c_uint16))
regions=bind('brick_annotation_regions',Buffer,C.c_void_p); note=bind('brick_annotation_note',Buffer,C.c_void_p,C.c_int)
update=bind('brick_update_annotation',C.c_int,C.c_void_p,C.c_int,C.POINTER(C.c_uint16),C.c_int)
save=bind('brick_save_file',C.c_int,C.c_void_p,C.c_char_p)
render=bind('brick_render',Buffer,C.c_void_p,C.c_int,C.c_int)
send=bind('brick_input',C.c_int,C.c_void_p,C.c_int,C.c_double,C.c_double,C.c_int,C.c_int)
def key(code, flags=0, char=None):
 send(d,3,0,0,code,flags)
 if char is not None: send(d,5,0,0,char,flags)
 send(d,4,0,0,code,flags)
def data(b):
 try:return C.string_at(b.data,b.length) if b.data else b''
 finally:free(b)
def text(s):return(C.c_uint16*(len(s.encode('utf-16-le'))//2+1)).from_buffer_copy(s.encode('utf-16-le')+b'\0\0')
d=open_pdf(str(fixture).encode(),None,Host()); assert d
try:
 assert select(d,0)
 assert state(d).flags & 64 and state(d).flags & 128 and not state(d).flags & 2
 assert focus(d,b'Name')
 # Confirm a real field selection changes the background, not just the caret.
 def field_pixels():
  pixels=data(render(d,612,792))
  return [pixels[i:i+3] for y in range(233,255)
          for i in range((y*612+54)*4,(y*612+88)*4,4)]
 normal=field_pixels()
 assert all_text(d)
 highlighted=field_pixels()
 def area(a,b):
  return sum(max(abs(x-y) for x,y in zip(p,q))>64 for p,q in zip(a,b))
 assert area(normal,highlighted)>110, 'Field selection has no visible background'
 send(d,3,0,0,39,0) # right arrow collapses the selection
 assert not data(selected(d)) and area(normal,field_pixels())<65
 send(d,1,55,548,0,0)
 send(d,0,69,548,0,64)
 assert data(selected(d))==b'Ad' and area(normal,field_pixels())>90
 send(d,2,69,548,0,0)
 assert data(selected(d))==b'Ad' and area(normal,field_pixels())>90
 assert all_text(d)
 print('PASS visible field selection on drag, select all and arrow key clearing')
 assert state(d).flags & 1 and state(d).flags & 2 and state(d).flags & 4
 assert data(selected(d))==b'Ada'
 replace(d,text('')); all_text(d); assert data(selected(d))==b''
 assert state(d).flags & 8 and undo(d); all_text(d); assert data(selected(d))==b'Ada'
 assert state(d).flags & 16 and redo(d); all_text(d); assert data(selected(d))==b''
 replace(d,text('Mira'))
 plain=data(render(d,612,792))
 key(0x41,2,1)  # Ctrl+A followed by translated WM_CHAR
 assert data(selected(d))==b'Mira'
 highlighted=data(render(d,612,792))
 # The selection must change more than the narrow caret in the field.
 assert sum(plain[i:i+3]!=highlighted[i:i+3] for y in range(231,257)
            for i in range((y*612+52)*4,(y*612+292)*4,4)) > 50
 print('PASS selected form text is visibly highlighted')
 replace(d,text('MiraXYZ'))
 key(8,char=8)  # WM_KEYDOWN + WM_CHAR must remove only Z
 key(37,1); key(37,1)
 assert data(selected(d))==b'XY'
 key(8)  # key-only Backspace removes the selected range
 key(36); key(39,1)
 assert data(selected(d))==b'M'
 key(46)  # forward Delete
 key(0x41,2)
 assert data(selected(d))==b'ira'
 replace(d,text('Mira'))
 send(d,1,54,548,0,64); send(d,0,150,548,0,64); send(d,2,150,548,0,0)
 assert data(selected(d))==b'Mira'
 print('PASS Ctrl+A, drag, Shift+Arrow, Backspace and Delete in a form')
 focus(d,b'ReadOnly'); assert not state(d).flags & 2
 assert data(value(d,b'Name'))==b'Mira'
 replace(d,text('Broken')); assert data(value(d,b'ReadOnly'))==b'Fixed'
 assert focus(d,b'Secret')
 replace(d,text('secret')); assert all_text(d)
 assert state(d).flags & 32 and not state(d).flags & 4 and data(selected(d))==b''
 print('PASS form clipboard state, replacement/deletion, undo/redo, read-only fields, and password copy protection')
 assert select(d,1)
 rects=(Rect*1)(Rect(65,670,55,22))
 assert add(d,0,rects,1,text(''),text('editing-highlight'))
 assert select(d,0)
 b=data(regions(d)); items=(Region*(len(b)//C.sizeof(Region))).from_buffer_copy(b)
 assert len(items)==1 and items[0].identifier==b'editing-highlight' and items[0].editable and not items[0].has_note
 assert data(note(d,items[0].index))==b''
 assert update(d,items[0].index,text('A useful note'),0)
 assert data(note(d,items[0].index))==b'A useful note'
 saved=root/'tmp/editing-saved.pdf'; assert save(d,str(saved).encode())
 assert any(a.get_object().get('/Contents')=='A useful note' for a in PdfReader(saved).pages[0]['/Annots'])
 reopened=open_pdf(str(saved).encode(),None,Host()); assert reopened
 try:
  assert select(reopened,0) and data(regions(reopened))
  pixels=data(render(reopened,612,792)); assert pixels[(120*612+66)*4:(120*612+66)*4+3] != b'\xff\xff\xff'
 finally:close(reopened)
 assert update(d,items[0].index,None,1) and data(regions(d))==b''
 assert save(d,str(saved).encode())
 assert all(a.get_object().get('/Subtype')!='/Highlight' for a in PdfReader(saved).pages[0]['/Annots'])
 print('PASS off-page highlight creation, selectable regions, empty notes, note editing, deletion, and saved PDF persistence')
finally:close(d)
