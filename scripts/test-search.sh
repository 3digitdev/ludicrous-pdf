#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p tmp
clang++ -std=c++17 -dynamiclib -Icore/include -Ivendor/pdfium/include core/brick_pdf.cpp \
  -Lvendor/pdfium/lib -lpdfium -Wl,-rpath,"$PWD/vendor/pdfium/lib" -o tmp/libbrick-search-tests.dylib
"${PYTHON:-python3}" tests/search_rotation.py
"${PYTHON:-python3}" tests/text_annotations.py
