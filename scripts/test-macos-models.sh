#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p tmp
swiftc -module-cache-path "$PWD/tmp/swift-test-module-cache" \
  macos/Sources/LudicrousPDF/RecentDocuments.swift macos/Tests/RecentDocumentsTests.swift \
  -o tmp/recent-documents-tests
tmp/recent-documents-tests
swiftc -module-cache-path "$PWD/tmp/swift-test-module-cache" \
  macos/Sources/LudicrousPDF/AppSettings.swift macos/Tests/AppSettingsTests.swift \
  -o tmp/app-settings-tests
tmp/app-settings-tests
swiftc -module-cache-path "$PWD/tmp/swift-test-module-cache" \
  macos/Sources/LudicrousPDF/TandemModels.swift macos/Tests/TandemTests.swift \
  -o tmp/tandem-model-tests
tmp/tandem-model-tests
swiftc -module-cache-path "$PWD/tmp/swift-test-module-cache" \
  macos/Sources/LudicrousPDF/PDFPageLayout.swift macos/Tests/PDFPageLayoutTests.swift \
  -o tmp/pdf-page-layout-tests
tmp/pdf-page-layout-tests
swiftc -module-cache-path "$PWD/tmp/swift-test-module-cache" \
  macos/Sources/LudicrousPDF/BrowserSearch.swift macos/Tests/BrowserSearchTests.swift \
  -o tmp/browser-search-tests
tmp/browser-search-tests
