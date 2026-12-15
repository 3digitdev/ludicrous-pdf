from pathlib import Path
from http.server import ThreadingHTTPServer,SimpleHTTPRequestHandler
from urllib.parse import unquote
paths={'book':'/Users/max/Downloads/PF 2e - Core Rulebook [4th Printing].pdf','triple':str(Path(__file__).resolve().parents[1]/'tmp/pdfs/rulebook-3x.pdf'),'sheet':'/Users/max/Downloads/Locke Character Sheet.pdf'}
class Handler(SimpleHTTPRequestHandler):
 def translate_path(self,path): return paths.get(path[5:],super().translate_path(path)) if path.startswith('/pdf/') else super().translate_path(path)
 def log_message(self,*args): pass
ThreadingHTTPServer(('127.0.0.1',8765),Handler).serve_forever()
