"""Create a synthetic script/calc fixture without modifying the supplied PDF."""
from pathlib import Path
import sys
from pypdf import PdfReader, PdfWriter
from pypdf.generic import DictionaryObject,NameObject,TextStringObject,ArrayObject
source = Path(sys.argv[1])
out = Path('tmp/scripted-sheet.pdf')
w = PdfWriter(clone_from=source)
w.root_object[NameObject("/OpenAction")] = w._add_object(DictionaryObject({NameObject("/S"): NameObject("/JavaScript"), NameObject("/JS"): TextStringObject('this.getField("Genere").value = "JavaScript enabled"; app.alert("Ludicrous PDF JavaScript smoke test");')}))
fields = w.get_fields()
# Locate the actual field object, not the get_fields() metadata snapshot.
for page in w.pages:
    for ref in page.get('/Annots',[]):
        field = ref.get_object()
        if field.get('/T') == 'PVmax':
            field[NameObject('/AA')] = DictionaryObject({NameObject('/C'): DictionaryObject({NameObject('/S'): NameObject('/JavaScript'),NameObject('/JS'): TextStringObject('event.value = Number(this.getField("PImax").value) * 2;')})})
            w.root_object['/AcroForm'][NameObject('/CO')] = ArrayObject([ref])
w.write(out)
print(out)
