#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
release="chromium/8206"
expected="805ce5fdf19f35a7b373163c43309bc242846d094402e7208014ad994953fcfd"
mkdir -p tmp vendor/pdfium
work=$(mktemp -d "$PWD/tmp/pdfium-download.XXXXXX")
trap 'rm -rf "$work"' EXIT
archive="$work/pdfium.tgz"
curl --fail --location --retry 3 "https://github.com/bblanchon/pdfium-binaries/releases/download/$release/pdfium-v8-mac-univ.tgz" -o "$archive"
digest=$(shasum -a 256 "$archive")
if [ "${digest%% *}" != "$expected" ]; then echo 'PDFium checksum mismatch' >&2; exit 1; fi
tar -xzf "$archive" -C vendor/pdfium
printf '%s\n' "$expected" > vendor/pdfium/ARCHIVE_SHA256
