#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [ ! -f vendor/pdfium/lib/libpdfium.dylib ]; then ./scripts/fetch-pdfium.sh; fi
mkdir -p tmp output/pdf
clang++ -std=c++17 -dynamiclib -Icore/include -Ivendor/pdfium/include core/brick_pdf.cpp \
  -Lvendor/pdfium/lib -lpdfium -Wl,-rpath,"$PWD/vendor/pdfium/lib" -o tmp/libbrick-sample-tests.dylib
"${PYTHON:-python3}" samples/tests/check_interactions.py
