#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [ ! -f vendor/pdfium/lib/libpdfium.dylib ]; then ./scripts/fetch-pdfium.sh; fi
./scripts/test-macos-models.sh
if [ -z "${PDF_TEST_PYTHON:-}" ]; then
  if [ ! -x tmp/test-venv/bin/python ]; then python3 -m venv tmp/test-venv; fi
  PDF_TEST_PYTHON="$PWD/tmp/test-venv/bin/python"
  if ! "$PDF_TEST_PYTHON" -c 'import reportlab, pypdf' 2>/dev/null; then
    "$PDF_TEST_PYTHON" -m pip install reportlab==4.4.9 pypdf==7.4.0
  fi
fi
PYTHON="$PDF_TEST_PYTHON" ./scripts/test-search.sh
PYTHON="$PDF_TEST_PYTHON" ./scripts/test-samples.sh
PYTHON="$PDF_TEST_PYTHON" bash ./scripts/test-editing.sh
