#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mode="${1:---release}"
if [ "$#" -gt 1 ] || { [ "$mode" != "--dev" ] && [ "$mode" != "--release" ]; }; then
  echo "Usage: $0 [--dev|--release]" >&2
  exit 2
fi
configuration=release
architectures="${LUDICROUS_ARCHS:-arm64 x86_64}"
if [ "$mode" = "--dev" ]; then
  configuration=debug
  architectures="$(uname -m)"
fi
export CLANG_MODULE_CACHE_PATH="$PWD/tmp/clang-module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/tmp/swift-module-cache"
if [ ! -f vendor/pdfium/lib/libpdfium.dylib ]; then ./scripts/fetch-pdfium.sh; fi
swift_options=(--scratch-path "$PWD/tmp/swift-build" --cache-path "$PWD/tmp/swiftpm-cache" --config-path "$PWD/tmp/swiftpm-config" --security-path "$PWD/tmp/swiftpm-security" --manifest-cache local --disable-sandbox)
mkdir -p "$PWD/tmp/swiftpm-cache" "$PWD/tmp/swiftpm-config" "$PWD/tmp/swiftpm-security"
binaries=()
for arch in $architectures; do
  swift build -c "$configuration" --arch "$arch" --product LudicrousPDF "${swift_options[@]}"
  # SwiftPM updates this alias after building. Resolve it now so the next
  # architecture cannot redirect an earlier binary in the universal build.
  bin_dir=""
  if [ -d "$PWD/tmp/swift-build/$configuration" ]; then
    bin_dir=$(cd "$PWD/tmp/swift-build/$configuration" && pwd -P)
  fi
  case "$bin_dir" in
    "$PWD/tmp/swift-build/$arch-apple-macosx/$configuration") ;;
    *) bin_dir=$(swift build -c "$configuration" --arch "$arch" "${swift_options[@]}" --show-bin-path) ;;
  esac
  binaries+=("$bin_dir/LudicrousPDF")
done
if [ ! -f macos/Resources/AppIcon.icns ] || [ ! -f assets/AppIcon.png ] || [ assets/AppIcon-source.png -nt macos/Resources/AppIcon.icns ] || [ scripts/build-icon.sh -nt macos/Resources/AppIcon.icns ] || [ scripts/render-print-shop.swift -nt macos/Resources/AppIcon.icns ]; then
  ./scripts/build-icon.sh
fi
if [ "$mode" = "--dev" ]; then
  python3 scripts/package-dev.py "${binaries[0]}"
  exit 0
fi
# Keep temporary app bundles out of Spotlight and launcher search results.
mkdir -p "$PWD/tmp/app-staging.noindex"
stage=$(mktemp -d "$PWD/tmp/app-staging.noindex/ludicrous-pdf-app.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/Ludicrous PDF.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$app/Contents/Resources/PDFium"
/usr/bin/lipo -create "${binaries[@]}" -output "$app/Contents/MacOS/LudicrousPDF"
cp vendor/pdfium/lib/libpdfium.dylib "$app/Contents/Frameworks/"
cp vendor/pdfium/LICENSE vendor/pdfium/VERSION vendor/pdfium/args.gn vendor/pdfium/ARCHIVE_SHA256 "$app/Contents/Resources/PDFium/"
cp -R vendor/pdfium/licenses "$app/Contents/Resources/PDFium/"
sparkle="$PWD/tmp/swift-build/artifacts/sparkle/Sparkle"
ditto "$sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
cp "$sparkle/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
cp LICENSE "$app/Contents/Resources/LudicrousPDF-LICENSE.txt"
cp macos/Resources/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
cp assets/AppIcon.png assets/Rainbow.png "$app/Contents/Resources/"
cp macos/Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app/Contents/Frameworks/libpdfium.dylib"
codesign --force --sign - "$app"
mkdir -p "$PWD/dist"
if [ -d "$PWD/dist/Ludicrous PDF.app" ]; then mv "$PWD/dist/Ludicrous PDF.app" "$stage/Previous.app"; fi
mv "$app" "$PWD/dist/Ludicrous PDF.app"
echo "Built $PWD/dist/Ludicrous PDF.app"
