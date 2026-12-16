"""Exercise real PDFium text selection, annotation persistence, and streamed saves."""
import ctypes as C
import os
import time
from pathlib import Path
from reportlab.pdfgen import canvas
from pypdf import PdfReader
from pypdf import PdfWriter
from pypdf.actions import JavaScript
from pypdf.generic import DictionaryObject, NameObject, TextStringObject

ROOT = Path(__file__).resolve().parents[1]
fixture = ROOT / 'tmp/text-selection.pdf'
c = canvas.Canvas(str(fixture), pagesize=(612, 792), invariant=1)
c.setFont('Helvetica', 18)
c.drawString(72, 720, 'Dragon guards the northern bridge.')
c.acroForm.textfield(name='Name', x=72, y=600, width=180, height=24, value='Ada')
c.acroForm.textfield(name='OpenCount', x=350, y=600, width=80, height=24, value='0')
c.acroForm.textfield(name='CloseCount', x=350, y=560, width=80, height=24, value='0')
c.showPage(); c.setFont('Helvetica', 18)
c.drawString(72, 720, 'Another dragon crosses the northern bridge.')
c.showPage(); c.save()
w = PdfWriter(clone_from=fixture)
w.pages[0][NameObject('/AA')] = DictionaryObject({
    NameObject(key): DictionaryObject({NameObject('/S'): NameObject('/JavaScript'), NameObject('/JS'): TextStringObject(
        f'this.getField("{field}").value = Number(this.getField("{field}").value) + 1;')})
    for key, field in [('/O', 'OpenCount'), ('/C', 'CloseCount')]
})
scripted = ROOT/'tmp/text-selection-scripted.pdf'; w.write(scripted); scripted.replace(fixture)

lib = C.CDLL(os.environ.get("BRICK_TEST_LIBRARY", str(ROOT / 'tmp/libbrick-search-tests.dylib')))
class Host(C.Structure): _fields_ = [('context', C.c_void_p), ('navigate', C.c_void_p), ('uri', C.c_void_p), ('alert', C.c_void_p)]
class Rect(C.Structure): _fields_ = [('x', C.c_double), ('y', C.c_double), ('width', C.c_double), ('height', C.c_double)]
class Range(C.Structure): _fields_ = [('start', C.c_int), ('length', C.c_int)]
class Buffer(C.Structure): _fields_ = [('data', C.c_void_p), ('length', C.c_size_t), ('width', C.c_int), ('height', C.c_int), ('stride', C.c_int)]
def bind(name, result, *args):
    f = getattr(lib, name); f.restype = result; f.argtypes = list(args); return f
open_pdf = bind('brick_open', C.c_void_p, C.c_char_p, C.c_char_p, Host)
close = bind('brick_close', None, C.c_void_p)
select = bind('brick_select_page', C.c_int, C.c_void_p, C.c_int)
count = bind('brick_text_count', C.c_int, C.c_void_p)
field_value = bind('brick_field_value', Buffer, C.c_void_p, C.c_char_p)
content = bind('brick_text_content', Buffer, C.c_void_p, C.c_int, C.c_int)
rects = bind('brick_text_rects', Buffer, C.c_void_p, C.c_int, C.c_int)
hit = bind('brick_text_hit', C.c_int, C.c_void_p, C.c_double, C.c_double)
word = bind('brick_text_word', Range, C.c_void_p, C.c_int)
mapped = bind('brick_view_rect', Rect, C.c_void_p, Rect)
rotate = bind('brick_set_rotation', None, C.c_void_p, C.c_int)
highlight = bind('brick_add_highlight', C.c_int, C.c_void_p, C.POINTER(Rect), C.c_int, C.POINTER(C.c_uint16), C.POINTER(C.c_uint16))
edit = bind('brick_edit_annotation', C.c_int, C.c_void_p, C.c_int, C.POINTER(C.c_uint16), C.POINTER(C.c_uint16), C.c_int)
save = bind('brick_save_file', C.c_int, C.c_void_p, C.c_char_p)
render = bind('brick_render', Buffer, C.c_void_p, C.c_int, C.c_int)
preview = bind('brick_render_preview', Buffer, C.c_void_p, C.c_int, C.c_int, C.c_int)
suspend = bind('brick_suspend', None, C.c_void_p)
free = bind('brick_free_buffer', None, Buffer)
timer_delay = bind('brick_timer_delay', C.c_int, C.c_void_p)
tick = bind('brick_tick', C.c_int, C.c_void_p)
def data(buffer):
    try: return C.string_at(buffer.data, buffer.length) if buffer.data else b''
    finally: free(buffer)
def utf16(text): return (C.c_uint16 * (len(text.encode('utf-16-le')) // 2 + 1)).from_buffer_copy(text.encode('utf-16-le') + b'\0\0')

doc = open_pdf(str(fixture).encode(), None, Host()); assert doc
try:
    assert timer_delay(doc) == -1
    assert select(doc, 0) and count(doc) >= 33
    assert data(field_value(doc, b'OpenCount')).decode() == '1'
    suspend(doc); suspend(doc); assert select(doc, 0)
    assert data(field_value(doc, b'OpenCount')).decode() == '1'
    assert data(field_value(doc, b'CloseCount')).decode() == '0'
    assert select(doc, 1) and select(doc, 0)
    assert data(field_value(doc, b'OpenCount')).decode() == '2'
    assert data(field_value(doc, b'CloseCount')).decode() == '1'
    print('PASS cache suspension preserves page JavaScript state; real navigation runs page actions once')
    assert select(doc, 1)
    opened = data(field_value(doc, b'OpenCount')); closed = data(field_value(doc, b'CloseCount'))
    assert data(preview(doc, 0, 612, 792))
    assert data(field_value(doc, b'OpenCount')) == opened and data(field_value(doc, b'CloseCount')) == closed
    assert data(content(doc, 0, 7)).decode() == 'Another'
    assert not data(preview(doc, 9999, 612, 792))
    assert not data(preview(doc, 0, 16000, 16000))
    assert select(doc, 0)
    print('PASS nearby page previews preserve active text/forms and never execute page-open/close JavaScript')
    assert data(content(doc, 0, 6)).decode() == 'Dragon'
    assert data(content(doc, -1, 6)) == b'' and data(content(doc, 9999, 5)) == b''
    result = word(doc, 3); assert (result.start, result.length) == (0, 6)
    raw = data(rects(doc, 0, 6)); selection = (Rect * (len(raw) // C.sizeof(Rect))).from_buffer_copy(raw)
    assert 0 < len(selection) <= 512
    for turn in range(4):
        rotate(doc, turn)
        r = mapped(doc, selection[0])
        assert 0 <= hit(doc, r.x + r.width / 2, r.y + r.height / 2) < 6
        r = mapped(doc, Rect(72, 600, 180, 24))
        assert hit(doc, r.x + r.width / 2, r.y + r.height / 2) == -2
    print('PASS rotated text hit-testing and word selection preserve form hit-testing')
    rotate(doc, 0)
    before = data(render(doc, 612, 792))
    identifier = utf16('tandem-test-highlight')
    assert highlight(doc, selection, len(selection), utf16('A useful note'), identifier)
    after = data(render(doc, 612, 792)); assert before != after
    output = ROOT / 'tmp/annotated-selection.pdf'
    assert save(doc, str(output).encode())
    pdf = PdfReader(output); a = pdf.pages[0]['/Annots'][-1].get_object()
    assert a['/Subtype'] == '/Highlight' and a['/Contents'] == 'A useful note'
    assert a['/NM'] == 'tandem-test-highlight' and len(a['/QuadPoints']) >= 8
    assert pdf.get_fields()['Name']['/V'] == 'Ada'
    print('PASS pastel highlight renders and note/quadpoints survive streamed save')
    assert select(doc, 1)
    assert edit(doc, 0, identifier, utf16('Updated note'), 0)
    suspend(doc)
    assert save(doc, str(output).encode())
    assert PdfReader(output).pages[0]['/Annots'][-1].get_object()['/Contents'] == 'Updated note'
    assert edit(doc, 0, identifier, utf16(''), 1)
    assert save(doc, str(output).encode())
    assert all(a.get_object().get('/NM') != 'tandem-test-highlight' for a in PdfReader(output).pages[0].get('/Annots', []))
    assert not save(doc, b'/nonexistent/path/test.pdf')
    print('PASS editing/removing off-page notes, suspension, and save failure handling')
finally: close(doc)

w = PdfWriter(clone_from=fixture)
w.add_open_action(JavaScript('this.timer = app.setTimeOut("this.getField(\'OpenCount\').value = 42;", 40);'))
timed = ROOT/'tmp/text-selection-timer.pdf'; w.write(timed)
doc = open_pdf(str(timed).encode(), None, Host()); assert doc
try:
    assert select(doc, 0)
    assert 10 <= timer_delay(doc) <= 40
    time.sleep(.07); tick(doc)
    assert data(field_value(doc, b'OpenCount')).decode() == '42'
    assert timer_delay(doc) == -1
    print('PASS PDF timers expose a deadline, fire JavaScript, and stop scheduling after completion')
finally: close(doc)
