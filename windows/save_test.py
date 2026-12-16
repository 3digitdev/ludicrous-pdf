"""Windows UTF-8 paths, suspended forms and non-destructive Save Copy."""
import ctypes as C
import shutil
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

root = Path(__file__).resolve().parents[1]
lib = C.CDLL(sys.argv[1])


class Host(C.Structure):
    _fields_ = [(name, C.c_void_p) for name in ("context", "navigate", "uri", "alert")]


class Buffer(C.Structure):
    _fields_ = [("data", C.c_void_p), ("length", C.c_size_t),
                ("width", C.c_int), ("height", C.c_int), ("stride", C.c_int)]


def bind(name, result, *args):
    func = getattr(lib, "brick_" + name)
    func.restype, func.argtypes = result, args
    return func


ptr, string, integer = C.c_void_p, C.c_char_p, C.c_int
load = bind("open", ptr, string, string, Host)
close = bind("close", None, ptr)
select = bind("select_page", integer, ptr, integer)
focus = bind("focus_field", integer, ptr, string)
select_all = bind("select_all", integer, ptr)
replace = bind("replace_selection", None, ptr, C.c_wchar_p)
commit = bind("commit", None, ptr)
suspend = bind("suspend", None, ptr)
dirty = bind("dirty", integer, ptr)
save = bind("save_file", integer, ptr, string)
field = bind("field_value", Buffer, ptr, string)
free = bind("free_buffer", None, Buffer)


def check_value(doc):
    value = field(doc, b"CharacterName")
    try:
        assert C.string_at(value.data, value.length) == b"Windows test"
    finally:
        free(value)


with TemporaryDirectory(dir=root / "tmp", prefix="Jos\u00e9 \u6587\u4ef6 ") as folder:
    source = Path(folder) / "Wayfarer \U0001f31f.pdf"
    out = Path(folder) / "Saved \u96ea.pdf"
    shutil.copyfile(root / "samples/wayfarer-character-sheet.pdf", source)
    doc = load(str(source).encode(), None, Host())
    assert doc
    try:
        assert select(doc, 0) and focus(doc, b"CharacterName") and select_all(doc)
        replace(doc, "Windows test")
        commit(doc)
        suspend(doc)
        assert select(doc, 0) and dirty(doc)
        check_value(doc)
        out.write_bytes(b"original")
        # Windows denies replacement while this file is open without share-delete.
        with out.open("rb") as locked:
            assert not save(doc, str(out).encode())
            assert locked.read() == b"original" and dirty(doc)
        assert not list(Path(folder).glob("*.tmp"))
        check_value(doc)
        assert save(doc, str(out).encode())
    finally:
        close(doc)
    doc = load(str(out).encode(), None, Host())
    assert doc
    try:
        assert select(doc, 0)
        check_value(doc)
    finally:
        close(doc)
print("PASS Unicode load, edit, suspend, resume, failed replacement, save and reopen")
