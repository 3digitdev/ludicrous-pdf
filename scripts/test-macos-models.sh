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
