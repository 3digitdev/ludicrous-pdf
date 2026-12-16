#!/usr/bin/env python3
"""Exercise actual mouse/form events through Brick's native PDFium/V8 core."""
import ctypes as C
import os
import json
from pathlib import Path
import sys
from pypdf import PdfReader

ROOT=Path(__file__).resolve().parents[2]
SAMPLE=ROOT/'samples/wayfarer-character-sheet.pdf'
LAYOUT=json.loads((ROOT/'samples/character-sheet-layout.json').read_text())
lib=C.CDLL(os.environ.get("BRICK_TEST_LIBRARY", str(ROOT/'tmp/libbrick-sample-tests.dylib')))
class Buffer(C.Structure):
    _fields_=[('data',C.c_void_p),('length',C.c_size_t),('width',C.c_int),('height',C.c_int),('stride',C.c_int)]
Alert=C.CFUNCTYPE(C.c_int,C.c_void_p,C.c_char_p,C.c_char_p,C.c_int)
alerts=[]
@Alert
def on_alert(context,message,title,kind):
    alerts.append(message.decode());return 1
class Host(C.Structure):
    _fields_=[('context',C.c_void_p),('navigate',C.c_void_p),('uri',C.c_void_p),('alert',Alert)]
host=Host(None,None,None,on_alert)

def bind(name,restype,*args):
    f=getattr(lib,name);f.restype=restype;f.argtypes=list(args);return f
open_pdf=bind('brick_open',C.c_void_p,C.c_char_p,C.c_char_p,Host)
close=bind('brick_close',None,C.c_void_p)
page=bind('brick_select_page',C.c_int,C.c_void_p,C.c_int)
field=bind('brick_field_value',Buffer,C.c_void_p,C.c_char_p)
focus=bind('brick_focus_field',C.c_int,C.c_void_p,C.c_char_p)
select=bind('brick_select_all',C.c_int,C.c_void_p)
replace=bind('brick_replace_selection',None,C.c_void_p,C.POINTER(C.c_uint16))
commit=bind('brick_commit',None,C.c_void_p)
input_event=bind('brick_input',C.c_int,C.c_void_p,C.c_int,C.c_double,C.c_double,C.c_int,C.c_int)
save=bind('brick_save',Buffer,C.c_void_p)
free=bind('brick_free_buffer',None,Buffer)
render=bind('brick_render',Buffer,C.c_void_p,C.c_int,C.c_int)

def val(doc,name):
    assert page(doc,LAYOUT[name]["page"])
    b=field(doc,name.encode())
    try:return C.string_at(b.data,b.length).decode() if b.data else ''
    finally:free(b)

def eq(doc,name,expected):
    actual=val(doc,name)
    assert actual==str(expected),f'{name}: expected {expected!r}; got {actual!r}'
    print(f'PASS {name} = {actual}')

def click(doc,name):
    spec=LAYOUT[name];assert page(doc,spec['page'])
    x0,y0,x1,y1=spec['rect'];x=(x0+x1)/2;y=(y0+y1)/2
    input_event(doc,0,x,y,0,0)
    input_event(doc,1,x,y,0,64);input_event(doc,2,x,y,0,0)

def edit(doc,name,text):
    assert page(doc,LAYOUT[name]['page']);assert focus(doc,name.encode())
    select(doc)
    raw=text.encode('utf-16-le')+b'\0\0';data=(C.c_uint16*(len(raw)//2)).from_buffer_copy(raw)
    replace(doc,data);commit(doc)

def write(doc,path):
    b=save(doc);assert b.data and b.length
    try:path.write_bytes(C.string_at(b.data,b.length))
    finally:free(b)

def capture(doc,stem):
    # Native PDFium output, including runtime JS visibility and regenerated form appearances.
    from PIL import Image
    for index in range(2):
        assert page(doc,index)
        b=render(doc,1224,1584);assert b.data
        try:
            image=Image.frombytes('RGBA',(b.width,b.height),C.string_at(b.data,b.length),'raw','BGRA',b.stride)
            image.save(ROOT/f'output/pdf/{stem}-page-{index+1}.png')
        finally:free(b)

reader=PdfReader(SAMPLE)
fields=reader.get_fields();assert len(fields)==50
widgets=[(p,ref,ref.get_object()) for p in reader.pages for ref in p['/Annots']]
assert len(widgets)==len(fields)
for p,ref,w in widgets:
    assert w['/T'] in fields and '/AP' in w
    assert ref in reader.trailer['/Root']['/AcroForm']['/Fields']
    if '/MaxLen' in w: assert len(str(w.get('/V',''))) <= int(w['/MaxLen'])
print('PASS canonical field tree and widget appearances: 50 fields')

(ROOT/'output/pdf').mkdir(parents=True,exist_ok=True)
doc=open_pdf(str(SAMPLE).encode(),None,host);assert doc
try:
    assert page(doc,0)
    eq(doc,'ScriptStatus','JavaScript ready')
    for name,expected in {'ArmorClass':17,'HitPointMax':30,'AttackBonus':'+5','PassivePerception':13,'SpellDC':10}.items():eq(doc,name,expected)
    capture(doc,'wayfarer-default')
    click(doc,'LoadMage')
    for name,expected in {'CharacterName':'Mira Ember','STR':8,'INT':16,'ArmorClass':12,'HitPointMax':21,'AttackBonus':'+5','SpellDC':13}.items():eq(doc,name,expected)
    assert 'EMBER DART' in val(doc,'SpellsText');print('PASS preset autofills fields on the second page')
    capture(doc,'wayfarer-mage')
    edit(doc,'Level','5');edit(doc,'INT','18')
    for name,expected in {'Proficiency':'+3','INTMod':'+4','AttackBonus':'+7','SpellDC':15,'HitPointMax':35}.items():eq(doc,name,expected)
    edit(doc,'Level','21')
    eq(doc,'Level',5);assert alerts and 'Level' in alerts[-1];print('PASS invalid level rejected with a document alert')
    edit(doc,'Level','5')  # Correct the rejected editor contents before proceeding.
    click(doc,'ToggleFeatures');eq(doc,'FeaturesCollapsed',1)
    click(doc,'ToggleNotes');eq(doc,'NotesCollapsed',0)
    click(doc,'ToggleSpells');eq(doc,'SpellsCollapsed',1)
    capture(doc,'wayfarer-toggled')
    saved=ROOT/'tmp/wayfarer-interactions-saved.pdf';write(doc,saved)
finally:close(doc)

saved_reader=PdfReader(saved);saved_fields=saved_reader.get_fields()
assert len(saved_fields)==50
assert saved_fields['CharacterName']['/V']=='Mira Ember'
assert str(saved_fields['Level']['/V'])=='5'
for p in saved_reader.pages:
    for ref in p['/Annots']:
        w=ref.get_object();name=w.get('/T')
        if name in ['FeaturesText','SpellsText']:assert int(w.get('/F',0))&2
        if name=='NotesText':assert not int(w.get('/F',0))&2
        if name=='CharacterName':assert w['/V']=='Mira Ember' and len(w['/AP']['/N'].get_data())>0
print('PASS saved canonical values, visibility flags, and appearance streams')

doc=open_pdf(str(saved).encode(),None,host);assert doc
try:
    assert page(doc,0)
    eq(doc,'CharacterName','Mira Ember');eq(doc,'Level',5);eq(doc,'SpellDC',15)
    eq(doc,'FeaturesCollapsed',1);eq(doc,'NotesCollapsed',0);eq(doc,'SpellsCollapsed',1)
    click(doc,'ToggleFeatures');eq(doc,'FeaturesCollapsed',0)
    click(doc,'ResetSheet')
    eq(doc,'CharacterName','Arden Vale');eq(doc,'Level',3);eq(doc,'AttackBonus','+5');eq(doc,'NotesCollapsed',1)
    click(doc,'LoadMage');click(doc,'LoadWarrior');eq(doc,'CharacterName','Arden Vale');eq(doc,'ArmorClass',17)
finally:close(doc)
print('All interactive sample checks passed.')
